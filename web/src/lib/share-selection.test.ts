import { expect, it } from "vitest";
import { shareSelection, ShareListTooLong } from "./share-selection";
import { storedSaveSpecs } from "./stored-download";
import { pickedFromInput, walkEntry } from "./drag";

it("preserves duplicate basenames in different folders from both picker and drop", async () => {
  const a = new File(["a"], "report.pdf");
  const b = new File(["bb"], "report.pdf");
  Object.defineProperty(a, "webkitRelativePath", { value: "合同/report.pdf" });
  const dropped = await walkEntry({ isFile: true, isDirectory: false, fullPath: "/财务/report.pdf", file: ok => ok(b) });
  const { files, names } = shareSelection([...pickedFromInput([a]), ...dropped]);
  expect(files).toEqual([a,b]);
  expect(names).toEqual(["合同/report.pdf","财务/report.pdf"]);
  expect(storedSaveSpecs({files:files.map((f,i)=>({name:names[i],size:f.size}))}).map(f=>f.path)).toEqual(names);
});
it("refuses ambiguous local paths before upload", () => {
  const file = new File([], "x");
  for (const path of ["../x","/x","dir\\x","dir//x","C:/x","./x","a/y","a/\u0000/x"]) {
    expect(() => shareSelection([{ file, path }])).toThrow();
  }
  expect(()=>shareSelection([{file,path:"A/x"},{file,path:"a/x"}])).toThrow();
  expect(()=>shareSelection([{file},{file,path:"x/x"}])).toThrow();
});

it("limits sealed manifest bytes including UTF-8 directory segments", () => {
  const file = new File([], "x");
  const picked = Array.from({length:1000}, (_,i) => ({file, path: "目录".repeat(10) + i + "/x"}));
  expect(() => shareSelection(picked)).toThrow(ShareListTooLong);
  expect(shareSelection(picked.slice(0, 100)).names).toHaveLength(100);
});
