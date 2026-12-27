import {withForwardSpool} from "./collection-spool";
import type { Review } from "./collection";
import { parseDeviceInbox } from "./device-inbox";
import { isSendable, supportedDevices, type DeviceRow } from "./device-list";
import { newIdempotencyKey, sendFilesToDevice, type OutgoingFile } from "./device-send";
import { writeStoredObject } from "./stored-download";

// Forward only after the owner has reviewed the manifest and selected a
// trusted destination. Never export the collection private key to a device.
export const forwardLimit = 32 * 1024 * 1024;

export async function destinations(signal: AbortSignal) {
  const r = await fetch("/api/devices", { credentials:"same-origin", cache:"no-store", redirect:"error", signal });
  if (!r.ok) throw new Error("Device list unavailable");
  return supportedDevices((await r.json()).devices ?? []).filter(isSendable);
}

export async function forward(review: Review, device: DeviceRow, signal: AbortSignal,
    progress: (sending:boolean, bytes:number) => void) {
  const key = parseDeviceInbox(device.Inbox)?.Key;
  const { receipt, manifest } = review;
  if (!isSendable(device) || !key) throw new Error("Device or size unsupported");
  const send=(files:OutgoingFile[])=>{
    signal.throwIfAborted();
    if (files.length!==receipt.files) throw new Error("Incomplete submission");
    return sendFilesToDevice({
      deviceID:device.ID,keyID:key.ID,keyGeneration:key.Generation,algorithm:key.Algorithm,publicKey:key.PublicKey,
    },files,{ttl:604800,idempotencyKey:newIdempotencyKey(),signal,onProgress:p => progress(true,p.sent)});
  };
  if (receipt.plain>forwardLimit) return withForwardSpool(receipt.plain,signal,target=>
    writeStoredObject({id:receipt.fileId,collection:true,key:review.key,manifest,signal,target,onProgress:n=>progress(false,n)}),send);
  const files: OutgoingFile[] = [];
  let total = 0;
  await writeStoredObject({
    id:receipt.fileId, collection:true, key:review.key, manifest, signal,
    onProgress: n => progress(false,n),
    target: {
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
    },
  });
  signal.throwIfAborted();
  if (files.length !== receipt.files || total !== receipt.plain) throw new Error("Incomplete submission");
  return send(files);
}
