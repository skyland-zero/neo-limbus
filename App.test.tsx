// `nsh test` runs this file in a headless runner (no native components): the
// viewer/preview renders nothing there, the app's own labels still show.
import { expect, open, test } from "nsh/test";

test("renders the Neo Limbus console shell", async () => {
  const app = await open("./App.tsx");
  expect(app.texts()).toContain("Neo Limbus");
  expect(app.texts()).toContain("远程窗口未打开");
});
