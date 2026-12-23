// `nsh test` runs this file in a headless runner (no native components): the
// RDP view renders nothing there, the app's own labels still show.
import { expect, open, test } from "nsh/test";

test("renders the session shell", async () => {
  const app = await open("./App.tsx");
  expect(app.texts()).toContain("neo-aalc · NSH 内嵌 RDP 子会话");
  expect(app.texts()).toContain("未连接");
});
