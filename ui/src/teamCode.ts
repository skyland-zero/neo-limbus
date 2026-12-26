// Pure TypeScript encoder/decoder for Limbus Company formation team share codes.
// Wire layout verified against R894/LimbusTeamCodes, eldritchtools, and live AALC codes:
//   team_code = base64(gzip(base64(70 bytes)))
//   70 bytes = 560 bits = 1 header bit (0) + 12 * 46-bit sinner blocks + 7 trailing zero bits
//   Each sinner block (MSB-first): 7b personality_mod | 4b slot_order | 5 * 7b ego_mod
//   personality_id = 10000 + sinnerId * 100 + personality_mod
//   ego_id         = 20000 + sinnerId * 100 + ego_mod (0 = empty)

import { Buffer } from "buffer";
import { gunzipSync, gzipSync } from "zlib";
import { getBaseEgoId, getBaseIdentityId, getSinnerKey } from "./catalog";
import type { SinnerLoadout } from "./types";

const BIT_LENGTH = 560;
const HEADER_BIT = "0";
const BYTE_LENGTH = BIT_LENGTH / 8; // 70

export interface DecodedTeamCode {
  loadouts: SinnerLoadout[];
  deployedCount: number;
  warnings: string[];
}

export function createDefaultLoadouts(): SinnerLoadout[] {
  const out: SinnerLoadout[] = [];
  for (let sinnerId = 1; sinnerId <= 12; sinnerId++) {
    out.push({
      sinnerId,
      identityId: getBaseIdentityId(sinnerId),
      order: 0,
      egos: [getBaseEgoId(sinnerId), "", "", "", ""],
    });
  }
  return out;
}

export function cloneLoadouts(list: readonly SinnerLoadout[]): SinnerLoadout[] {
  return list.map((s) => ({
    sinnerId: s.sinnerId,
    identityId: s.identityId,
    order: s.order,
    egos: [s.egos[0], s.egos[1], s.egos[2], s.egos[3], s.egos[4]],
  }));
}

function intToBits(val: number, width: number): string {
  const clamped = Math.max(0, Math.min((1 << width) - 1, Math.trunc(val)));
  return clamped.toString(2).padStart(width, "0");
}

function bytesToBits(bytes: Uint8Array): string {
  let out = "";
  for (let i = 0; i < bytes.length; i++) {
    out += bytes[i]!.toString(2).padStart(8, "0");
  }
  return out;
}

function bitsToBytes(bits: string): Uint8Array {
  const padded = bits.padEnd(BIT_LENGTH, "0");
  const out = new Uint8Array(BYTE_LENGTH);
  for (let i = 0; i < BYTE_LENGTH; i++) {
    out[i] = Number.parseInt(padded.slice(i * 8, i * 8 + 8), 2);
  }
  return out;
}

function parseMod(idStr: string, base: number, sinnerId: number): number {
  const trimmed = idStr.trim();
  if (!trimmed) return 0;
  const num = Number.parseInt(trimmed, 10);
  if (!Number.isFinite(num) || num <= 0) return 0;
  const expectedBase = base + sinnerId * 100;
  if (num >= expectedBase && num < expectedBase + 128) {
    return num - expectedBase;
  }
  if (num >= 1 && num <= 127) return num;
  return 0;
}

export function encodeTeamCode(loadouts: readonly SinnerLoadout[]): string {
  const bySinner = new Map<number, SinnerLoadout>();
  for (const l of loadouts) bySinner.set(l.sinnerId, l);

  let bits = HEADER_BIT;
  for (let sinnerId = 1; sinnerId <= 12; sinnerId++) {
    const slot = bySinner.get(sinnerId);
    const idMod = slot ? parseMod(slot.identityId, 10000, sinnerId) : 1;
    const order = slot && slot.order >= 1 && slot.order <= 12 ? slot.order : 0;
    bits += intToBits(idMod, 7);
    bits += intToBits(order, 4);
    for (let e = 0; e < 5; e++) {
      const egoMod = slot ? parseMod(slot.egos[e] ?? "", 20000, sinnerId) : e === 0 ? 1 : 0;
      bits += intToBits(egoMod, 7);
    }
  }
  const raw = bitsToBytes(bits);
  const innerB64 = Buffer.from(raw).toString("base64");
  const gz = new Uint8Array(gzipSync(Buffer.from(innerB64, "utf8"), { level: 9 }));
  if (gz.length >= 10) {
    // Match Unity/C# GZipStream header metadata (XFL=0x00, OS=0x0a)
    gz[4] = 0;
    gz[5] = 0;
    gz[6] = 0;
    gz[7] = 0;
    gz[8] = 0x00;
    gz[9] = 0x0a;
  }
  return Buffer.from(gz).toString("base64");
}

export function decodeTeamCode(rawCode: string): DecodedTeamCode {
  const cleaned = rawCode.replace(/\s+/g, "");
  if (!cleaned) {
    throw new Error("编队码为空");
  }
  let compressed: Buffer;
  try {
    compressed = Buffer.from(cleaned, "base64");
  } catch {
    throw new Error("编队码不是有效的 Base64 字符串");
  }
  if (compressed.length < 18 || compressed[0] !== 0x1f || compressed[1] !== 0x8b) {
    throw new Error("编队码不是有效的 Gzip 数据（可能已损坏或截断）");
  }
  let decompressed: Buffer;
  try {
    decompressed = gunzipSync(compressed);
  } catch {
    throw new Error("编队码 Gzip 解压失败（校验和错误或内容损坏）");
  }
  const innerB64 = decompressed.toString("utf8").trim();
  const raw = Buffer.from(innerB64, "base64");
  if (raw.length !== BYTE_LENGTH) {
    throw new Error(`编队码解码长度异常（期望 ${BYTE_LENGTH} 字节，实际 ${raw.length} 字节）`);
  }

  const bits = bytesToBits(raw);
  const cursorBase = 1;
  const loadouts: SinnerLoadout[] = [];
  const warnings: string[] = [];
  const seenOrders = new Set<number>();

  for (let i = 0; i < 12; i++) {
    const sinnerId = i + 1;
    const base = cursorBase + i * 46;
    const idMod = Number.parseInt(bits.slice(base, base + 7), 2);
    const rawOrder = Number.parseInt(bits.slice(base + 7, base + 11), 2);
    const egos: [string, string, string, string, string] = ["", "", "", "", ""];
    for (let e = 0; e < 5; e++) {
      const start = base + 11 + e * 7;
      const egoMod = Number.parseInt(bits.slice(start, start + 7), 2);
      if (egoMod > 0) egos[e] = String(20000 + sinnerId * 100 + egoMod);
    }
    let order = rawOrder;
    if (order > 12) {
      warnings.push(`罪人 #${sinnerId} 顺位异常(${order})，已重置为未上场`);
      order = 0;
    } else if (order > 0) {
      if (seenOrders.has(order)) {
        warnings.push(`存在重复出战顺位 #${order}`);
      }
      seenOrders.add(order);
    }
    loadouts.push({
      sinnerId,
      identityId: idMod > 0 ? String(10000 + sinnerId * 100 + idMod) : getBaseIdentityId(sinnerId),
      order,
      egos,
    });
  }

  const deployedCount = loadouts.filter((s) => s.order > 0).length;
  return { loadouts, deployedCount, warnings };
}

export function tryDecodeTeamCode(rawCode: string): DecodedTeamCode | null {
  try {
    return decodeTeamCode(rawCode);
  } catch {
    return null;
  }
}

/** Normalize deployment orders into dense 1..N while keeping relative order. */
export function compactLoadoutOrders(loadouts: readonly SinnerLoadout[]): SinnerLoadout[] {
  const next = cloneLoadouts(loadouts);
  const deployed = next
    .filter((s) => s.order > 0)
    .sort((a, b) => a.order - b.order || a.sinnerId - b.sinnerId);
  deployed.forEach((s, idx) => {
    s.order = idx + 1;
  });
  return next;
}

export function toggleLoadoutDeploy(loadouts: readonly SinnerLoadout[], sinnerId: number): SinnerLoadout[] {
  const next = cloneLoadouts(loadouts);
  const target = next.find((s) => s.sinnerId === sinnerId);
  if (!target) return next;
  if (target.order > 0) {
    target.order = 0;
    return compactLoadoutOrders(next);
  }
  const maxOrder = next.reduce((m, s) => Math.max(m, s.order), 0);
  target.order = Math.min(12, maxOrder + 1);
  return compactLoadoutOrders(next);
}

export function moveLoadoutOrder(
  loadouts: readonly SinnerLoadout[],
  sinnerId: number,
  delta: -1 | 1,
): SinnerLoadout[] {
  const next = compactLoadoutOrders(loadouts);
  const deployed = next.filter((s) => s.order > 0).sort((a, b) => a.order - b.order);
  const idx = deployed.findIndex((s) => s.sinnerId === sinnerId);
  const swapIdx = idx + delta;
  if (idx < 0 || swapIdx < 0 || swapIdx >= deployed.length) return next;
  const tmp = deployed[idx]!.order;
  deployed[idx]!.order = deployed[swapIdx]!.order;
  deployed[swapIdx]!.order = tmp;
  return next;
}

export function swapLoadoutOrder(
  loadouts: readonly SinnerLoadout[],
  sinnerA: number,
  sinnerB: number,
): SinnerLoadout[] {
  if (sinnerA === sinnerB) return compactLoadoutOrders(loadouts);
  const next = compactLoadoutOrders(loadouts);
  const a = next.find((s) => s.sinnerId === sinnerA);
  const b = next.find((s) => s.sinnerId === sinnerB);
  if (!a || !b) return next;
  const tmp = a.order;
  a.order = b.order;
  b.order = tmp;
  return compactLoadoutOrders(next);
}

export function pinLoadoutFirst(
  loadouts: readonly SinnerLoadout[],
  sinnerId: number,
): SinnerLoadout[] {
  const next = compactLoadoutOrders(loadouts);
  const target = next.find((s) => s.sinnerId === sinnerId);
  if (!target) return next;
  const others = next
    .filter((s) => s.sinnerId !== sinnerId && s.order > 0)
    .sort((a, b) => a.order - b.order);
  target.order = 1;
  others.forEach((s, idx) => {
    s.order = idx + 2;
  });
  return next;
}

export function orderedSinnerKeys(loadouts: readonly SinnerLoadout[]): { front: string[]; back: string[] } {
  const deployed = loadouts
    .filter((s) => s.order > 0)
    .sort((a, b) => a.order - b.order)
    .map((s) => getSinnerKey(s.sinnerId));
  return {
    front: deployed.slice(0, 7),
    back: deployed.slice(7),
  };
}
