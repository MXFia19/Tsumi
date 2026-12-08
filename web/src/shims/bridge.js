// No Electron main process: the microphone is the browser's to allow (voice.js asks nothing when there is no invoke).
export const IPC = {
  emit () {},
  on () {},
  off () {},
  once () {}
}
export const ELECTRON = null
