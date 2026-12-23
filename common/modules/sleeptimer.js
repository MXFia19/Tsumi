import { writable } from 'simple-store-svelte'

// Sleep timer of the player: playback stops after a while, or at the end of the episode. One for the app: it goes on
// from one episode to the next. routes/player/PlayerPage.svelte shows it and stops the playback.
// iOS: ios-native/Tsumi/Services/SleepTimer.swift follows the same rules.

export const SLEEP_MINUTES = [15, 30, 45, 60, 90]
/** Seconds before the end from which the player offers more time. */
export const SLEEP_WARNING_S = 60

/**
 * @typedef {number | 'episode' | null} SleepChoice minutes, the end of the episode, or no timer
 * @typedef {{ choice: SleepChoice, left: number }} SleepState left: seconds (Infinity for the end of the episode)
 */

export class SleepTimer {
  /** @type {import('simple-store-svelte').Writable<SleepState | null>} null: no timer */
  state = writable(null)
  /** Stops the playback. false: not now (the next episode is loading), asked again a second later. @type {(() => boolean | void) | null} */
  onSleep = null
  #endsAt = 0
  #interval = null
  #now

  /** @param {() => number} [now] */
  constructor (now = Date.now) {
    this.#now = now
  }

  /** @param {SleepChoice} choice */
  set (choice) {
    clearInterval(this.#interval)
    this.#interval = null
    if (choice === 'episode') this.state.value = { choice, left: Infinity }
    else if (choice > 0) {
      this.#endsAt = this.#now() + choice * 60_000
      this.state.value = { choice, left: choice * 60 }
      this.#interval = setInterval(() => this.tick(), 1000)
      this.#interval.unref?.()
    } else this.state.value = null
  }

  /** More time, from now: the menu keeps the first choice. */
  extend (minutes) {
    if (!this.#interval) return
    this.#endsAt = this.#now() + minutes * 60_000
    this.tick()
  }

  tick () {
    if (!this.#interval) return
    // From the clock, not from the ticks: they stop while the computer sleeps.
    const left = Math.max(0, Math.ceil((this.#endsAt - this.#now()) / 1000))
    if (left) this.state.update(state => ({ ...state, left }))
    else if (this.onSleep?.() !== false) this.set(null)
  }

  /** Nothing starts by itself after this episode. */
  get stopsAfterEpisode () {
    return this.state.value?.choice === 'episode'
  }
}

/** "29 min", "45 s", '' for the end of the episode. */
export function sleepLeft (state) {
  if (!state || !Number.isFinite(state.left)) return ''
  return state.left > SLEEP_WARNING_S ? `${Math.ceil(state.left / 60)} min` : `${state.left} s`
}

export const sleepTimer = new SleepTimer()
