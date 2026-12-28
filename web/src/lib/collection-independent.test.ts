import {it,expect,vi} from "vitest";
import type {Review} from "./collection";
import {saveIndependently,finishIndependentSave} from "./collection-independent";

function fixture(){
  const item={slices:true,receipt:{fileId:"c".repeat(32),wire:0},
    manifest:{files:["dir/a","dir/b","dir/c"].map(name=>({name,size:0}))}} as Review;
  const seen:string[]=[];
  const save=async(prior:number[],failure?:Error)=>{
    const update=vi.fn();
    await saveIndependently(item,prior,new AbortController().signal,update,undefined,
      async()=>({delivery:"localCommit",label:"drive",async file(name,size,path){
        seen.push(path!);
        return {async write(){},async close(){if(name==="b"&&failure)throw failure;}};
      }}));
    return update;
  };
  return {save,seen};
}
it("keeps going past a failed close and retries only the missing file",async()=>{
  const {save,seen}=fixture();
  const update=await save([],new Error("close"));
  expect(update).toHaveBeenLastCalledWith([0,2],[1]);
  const retry=await save([0,2]);
  expect(retry).toHaveBeenLastCalledWith([0,2,1],[]);
  expect(seen).toEqual(["dir/a","dir/b","dir/c","dir/b"]);
});
it("stops on drive removal, picks a fresh destination and preserves the old prefix",async()=>{
  const {save,seen}=fixture();
  await expect(save([],new DOMException("offline","NotFoundError"))).rejects.toThrow();
  expect(seen).toEqual(["dir/a","dir/b"]);
  await save([0]);
  expect(seen).toEqual(["dir/a","dir/b","dir/b","dir/c"]);
});

it("retires only the completed submission from an earlier batch retry", async () => {
  const partial = new Map([["a", 2], ["b", 1]]);
  const retry = finishIndependentSave("a", partial, {ids:["a","b"], zip:false});
  expect(retry).toEqual({ids:["b"], zip:false});
  expect([...partial]).toEqual([["b",1]]);
  expect(finishIndependentSave("b", partial, retry)).toBeUndefined();
  expect(partial.size).toBe(0);
});
