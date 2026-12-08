// node:path for the trackers of the PC app (electron/src/main/simkl.js, mdblist.js): only join, to name their secret
// (shims/secretFile.js).

/** @param {...string} parts */
export function join (...parts) {
  return parts.join('/')
}
