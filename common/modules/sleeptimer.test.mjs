// Sleep timer of the player. Run with: node common/modules/sleeptimer.test.mjs
import assert from 'node:assert/strict'
import { SleepTimer, sleepLeft } from './sleeptimer.js'

let passed = 0
let failed = 0
function test (name, fn) {
  try {
    fn()
    passed++
    console.log(`ok - ${name}`)
  } catch (error) {
    failed++
    console.error(`FAIL - ${name}\n${error?.stack || error}`)
  }
}

function timer () {
  const clock = { now: 1_000_000, slept: 0 }
  const sleep = new SleepTimer(() => clock.now)
  sleep.onSleep = () => { clock.slept++ }
  const after = (seconds) => {
    clock.now += seconds * 1000
    sleep.tick()
  }
  return { clock, sleep, after }
}

test('stops once, after the time chosen', () => {
  const { clock, sleep, after } = timer()
  sleep.set(30)
  assert.deepEqual(sleep.state.value, { choice: 30, left: 1800 })
  after(1799)
  assert.equal(sleep.state.value.left, 1)
  assert.equal(clock.slept, 0)
  after(1)
  assert.equal(clock.slept, 1)
  assert.equal(sleep.state.value, null)
  after(60)
  assert.equal(clock.slept, 1)
})

test('the computer slept past the end: stops when it wakes up', () => {
  const { clock, sleep, after } = timer()
  sleep.set(15)
  after(10_000)
  assert.equal(clock.slept, 1)
})

test('not while the next episode loads: asked again', () => {
  const { sleep, after } = timer()
  let loading = true
  sleep.onSleep = () => !loading
  sleep.set(15)
  after(900)
  assert.ok(sleep.state.value)
  loading = false
  after(1)
  assert.equal(sleep.state.value, null)
})

test('more time, turned off, changed', () => {
  const { clock, sleep, after } = timer()
  sleep.set(15)
  after(880)
  sleep.extend(15)
  assert.deepEqual(sleep.state.value, { choice: 15, left: 900 })
  after(30)
  sleep.set(60)
  assert.equal(sleep.state.value.left, 3600)
  sleep.set(null)
  assert.equal(sleep.state.value, null)
  after(10_000)
  assert.equal(clock.slept, 0)
  sleep.extend(15)
  assert.equal(sleep.state.value, null)
})

test('end of the episode: no clock', () => {
  const { clock, sleep, after } = timer()
  sleep.set(15)
  sleep.set('episode')
  assert.equal(sleep.stopsAfterEpisode, true)
  after(100_000)
  assert.equal(clock.slept, 0)
  assert.equal(sleep.stopsAfterEpisode, true)
  sleep.set(null)
  assert.equal(sleep.stopsAfterEpisode, false)
})

test('text', () => {
  assert.equal(sleepLeft({ choice: 30, left: 1800 }), '30 min')
  assert.equal(sleepLeft({ choice: 30, left: 1741 }), '30 min')
  assert.equal(sleepLeft({ choice: 30, left: 61 }), '2 min')
  assert.equal(sleepLeft({ choice: 30, left: 60 }), '60 s')
  assert.equal(sleepLeft({ choice: 'episode', left: Infinity }), '')
  assert.equal(sleepLeft(null), '')
})

console.log(`\n${passed} passed, ${failed} failed`)
process.exit(failed ? 1 : 0)
