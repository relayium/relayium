// node-gyp 12 downloads headers into a writable stream. tar 8 takes an input
// instead. Remove this adapter when node-gyp supports that interface.
const { Duplex, Readable } = require("node:stream");
const { finished } = require("node:stream/promises");
const tar = require("tar");

exports.extract = function extract(options) {
  if (options.file) return tar.extract(options);
  return Duplex.from(async (source) => {
    const download = Readable.from(source);
    try {
      await tar.extract({ ...options, input: download.iterator({ destroyOnReturn: false }) });
      // tar may stop at the end marker. node-gyp hashes the entire response.
      await finished(download.resume());
    } finally {
      download.destroy();
    }
  });
};
