// The one helper of common/modules/util.js the Watch Together engine uses (the module itself pulls in the app).
export function generateRandomHexCode (len) {
  let hexCode = ''
  while (hexCode.length < len) hexCode += (Math.round(Math.random() * 15)).toString(16)
  return hexCode
}
