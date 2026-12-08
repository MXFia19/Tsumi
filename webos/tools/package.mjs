// Packs build/app and build/service (webpack.config.cjs) into dist/<id>_<version>_all.ipk with ares-package
// (@webos-tools/cli), and with --install [device] installs it on a TV set up with ares-setup-device, then starts it.
//   node tools/package.mjs
//   node tools/package.mjs --install            (the default device of ares-setup-device)
//   node tools/package.mjs --install my-tv
import { spawnSync } from 'node:child_process'
import { existsSync, readFileSync, mkdirSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..')
const APP = join(ROOT, 'build', 'app')
const SERVICE = join(ROOT, 'build', 'service')
const DIST = join(ROOT, 'dist')

const args = process.argv.slice(2)
const install = args.includes('--install')
const device = install ? args[args.indexOf('--install') + 1] : undefined

function fail (message) {
  console.error(`✗ ${message}`)
  process.exit(1)
}

function run (command, commandArgs) {
  console.log(`> ${command} ${commandArgs.join(' ')}`)
  // ares-* are .cmd scripts on Windows: run through the shell, as one quoted command line.
  const result = process.platform === 'win32'
    ? spawnSync([command, ...commandArgs.map(arg => `"${arg}"`)].join(' '), { stdio: 'inherit', shell: true })
    : spawnSync(command, commandArgs, { stdio: 'inherit' })
  if (result.status !== 0) fail(`${command} failed (${result.status ?? result.error?.message})`)
}

for (const path of [join(APP, 'appinfo.json'), join(APP, 'index.html'), join(SERVICE, 'service.js'), join(SERVICE, 'services.json')]) {
  if (!existsSync(path)) fail(`${path} is missing: build first (webpack, see README.md)`)
}
const info = JSON.parse(readFileSync(join(APP, 'appinfo.json'), 'utf8'))
const services = JSON.parse(readFileSync(join(SERVICE, 'services.json'), 'utf8'))
if (services.id !== `${info.id}.service`) fail(`service id ${services.id} does not start with the app id ${info.id}`)

mkdirSync(DIST, { recursive: true })
run('ares-package', [APP, SERVICE, '--outdir', DIST, '--no-minify'])
const ipk = join(DIST, `${info.id}_${info.version}_all.ipk`)
if (!existsSync(ipk)) fail(`${ipk} was not made`)
console.log(`✓ ${ipk}`)

if (install) {
  const target = device && !device.startsWith('--') ? ['--device', device] : []
  run('ares-install', [...target, ipk])
  run('ares-launch', [...target, info.id])
}
