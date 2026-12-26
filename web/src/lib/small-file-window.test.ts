import { expect, it } from "vitest";
import { smallFileWindow } from "./small-file-window";
it("backs off on slow or failed transfers and respects the two-object cap",()=>{
  const w=smallFileWindow();
  w.record(3000,true);
  expect(w.slots).toBe(1);
  for(let i=0;i<3;i++)w.record(50,true);
  expect(w.slots).toBe(1);
  w.record(50,true);
  expect(w.slots).toBe(2);
  for(let i=0;i<20;i++)w.record(50,true);
  expect(w.slots).toBe(2);
  w.record(10,false);
  expect(w.slots).toBe(1);
  w.reset();
  expect(w.slots).toBe(2);
});
