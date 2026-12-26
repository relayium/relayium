import type { PickedFile } from "./drag";
import { validateManifestFiles } from "./manifest";
import { safeSegments } from "./zip";

export class ShareListTooLong extends Error {}

// Stored-Wire encodes folders in the encrypted name, as the native clients do.
// Keep File objects intact so a large folder is never copied into memory.
export function shareSelection(picked: PickedFile[]) {
  const files = picked.map(p => p.file);
  const names = picked.map(({file, path}) => path ?? file.name);
  const entries = files.map((file, i) => ({name: names[i], size: file.size}));
  validateManifestFiles(entries);
  // The service limits the sealed document, including its 16-byte tag.
  if (new TextEncoder().encode(JSON.stringify({files: entries})).length + 16 > 65536)
    throw new ShareListTooLong();
  const paths = new Set<string>();
  const parents = new Set<string>();
  for (const [i, name] of names.entries()) {
    const parts = safeSegments(name);
    if (parts.join("/") !== name || parts.at(-1) !== files[i].name || /[\0-\x1f\u202a-\u202e\u2066-\u2069]/u.test(name))
      throw new Error("Invalid relative path");
    const key = name.normalize("NFC").toLowerCase();
    if (paths.has(key) || parents.has(key)) throw new Error("Conflicting paths");
    paths.add(key);
    for (let slash = key.indexOf("/"); slash !== -1; slash = key.indexOf("/", slash + 1)) {
      const parent = key.slice(0, slash);
      if (paths.has(parent)) throw new Error("Conflicting paths");
      parents.add(parent);
    }
  }
  return { files, names };
}
