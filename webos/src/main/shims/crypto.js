// node:crypto for electron/src/main/traktAuth.js, imported by mdblist.js: its PKCE serves the MDBList sign-in, which comes
// back through a tsumi:// link that webOS can't hand to the app. The TV build has no MDBList Client ID, so it never
// starts (the personal API key works).

export function randomBytes () {
  throw new Error('node:crypto is not available on the TV')
}

export function createHash () {
  throw new Error('node:crypto is not available on the TV')
}
