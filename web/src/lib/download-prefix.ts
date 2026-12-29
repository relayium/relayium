import {openBlocks, type Blocks} from "./collection-cache";

export class MissingDownloadBlock extends Error {}
const block = 1 << 20;
export const shareCacheOwner = "stored-share-v1";

// This object is created only after fresh link metadata and the manifest
// have been read. Leave a nonempty tail so replay always needs a live GET.
export class DownloadPrefix {
  private pending = new Uint8Array(block);
  private used = 0;
  private next = 0;
  constructor(readonly wire: number, private blocks: Blocks) {
    while (this.next + block < wire && blocks.offsets.has(this.next)) this.next += block;
  }
  static async open(id:string, wire:number, expires:number, unavailable:()=>void) {
    const blocks = await openBlocks({owner:shareCacheOwner,unavailable},
      {fileId:id,wire,committed:expires,fileExpires:expires},0);
    return new DownloadPrefix(wire,blocks);
  }
  get offset() { return this.next; }
  async *replay() {
    for (let at=0; at<this.next; at+=block) {
      const bytes=await this.blocks.read(at);
      if (bytes?.length!==block) throw new MissingDownloadBlock("Missing download block");
      yield bytes;
    }
  }
  async append(data:Uint8Array) {
    for (let pos=0; pos<data.length && this.next+block<this.wire;) {
      const n=Math.min(data.length-pos,block-this.used);
      this.pending.set(data.subarray(pos,pos+n),this.used);
      this.used+=n;
      pos+=n;
      if(this.used===block){
        await this.blocks.write(this.next,this.pending);
        this.next+=block;
        this.used=0;
      }
    }
  }
  clear() { return this.blocks.clear(); }
  close() { this.blocks.close(); }
}
