import {withForwardSpool} from "./collection-spool";
import type { Review } from "./collection";
import { parseDeviceInbox } from "./device-inbox";
import { isSendable, supportedDevices, type DeviceRow } from "./device-list";
import { newIdempotencyKey, sendFilesToDevice, type OutgoingFile } from "./device-send";
import {readSelected} from "./collection-slice";
import type { SaveTarget } from "./filesink";
import { storedSaveSpecs,writeStoredObject } from "./stored-download";

// Forward only after the owner has reviewed the manifest and selected a
// trusted destination. Never export the collection private key to a device.
export const forwardLimit = 32 * 1024 * 1024;

export async function destinations(signal: AbortSignal) {
  const r = await fetch("/api/devices", { credentials:"same-origin", cache:"no-store", redirect:"error", signal });
  if (!r.ok) throw new Error("Device list unavailable");
  return supportedDevices((await r.json()).devices ?? []).filter(isSendable);
}

export async function forward(review: Review, device: DeviceRow, signal: AbortSignal,
    progress: (sending:boolean, bytes:number) => void,index?:number) {
  const key = parseDeviceInbox(device.Inbox)?.Key;
  const { receipt, manifest } = review;
  const single=index!==undefined?storedSaveSpecs(manifest)[index]:undefined;
  if(index!==undefined && (!review.slices||!single||!single.size))throw new Error("Invalid selection");
  const bytes=single?.size??receipt.plain;
  const count=single?1:receipt.files;
  async function verify(target:SaveTarget){
    if(index!==undefined&&single){
      await readSelected(review,index,signal,n=>progress(false,n),await target.file(single.name,single.size));
      await target.done?.();
      return;
    }
    await writeStoredObject({id:receipt.fileId,collection:true,key:review.key,manifest,signal,target,onProgress:n=>progress(false,n)});
  }
  if (!isSendable(device) || !key) throw new Error("Device or size unsupported");
  const send=(files:OutgoingFile[])=>{
    signal.throwIfAborted();
    if (files.length!==count) throw new Error("Incomplete submission");
    return sendFilesToDevice({
      deviceID:device.ID,keyID:key.ID,keyGeneration:key.Generation,algorithm:key.Algorithm,publicKey:key.PublicKey,
    },files,{ttl:604800,idempotencyKey:newIdempotencyKey(),signal,onProgress:p => progress(true,p.sent)});
  };
  if (bytes>forwardLimit) return withForwardSpool(bytes,signal,verify,send);
  const files: OutgoingFile[] = [];
  let total = 0;
  await verify({
      label:"Device Inbox",
      async file(name,size,path) {
        const pieces: ArrayBuffer[] = [];
        let count = 0;
        return {
          async write(chunk) {
            count += chunk.length;
            total += chunk.length;
            if (count > size || total > forwardLimit) throw new Error("Size exceeded");
            pieces.push(chunk.slice().buffer);
          },
          async close() {
            if (count !== size) throw new Error("Incomplete file");
            files.push({file:new File(pieces,name),path});
          },
        };
      },
  });
  signal.throwIfAborted();
  if (files.length !== count || total !== bytes) throw new Error("Incomplete submission");
  return send(files);
}
