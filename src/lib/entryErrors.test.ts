import { describe, expect, test } from 'vitest'
import {
  PinRefusedError,
  entryErrorMessage,
  isRefusal,
  pinRefusal,
  pinRefusalMessage,
} from './entryErrors'

describe('entryErrorMessage', () => {
  test('wrong PIN gets a clear message', () => {
    expect(entryErrorMessage({ message: 'pin_wrong', code: 'P0001' })).toBe(
      'PIN incorrecto. Vuelva a intentarlo.',
    )
  })

  test('every code from register_account_entry has a Spanish message', () => {
    for (const code of [
      'pin_wrong',
      'account_invalid',
      'entry_empty',
      'description_vague',
      'date_before_first_period',
    ]) {
      expect(entryErrorMessage({ message: code })).not.toBe(code)
    }
  })

  test('every PIN reset code (0018) has a Spanish message, and can be fixed on the spot', () => {
    for (const code of ['pin_reset_pending', 'pin_reset_not_pending', 'pin_invalid']) {
      expect(entryErrorMessage({ message: code })).not.toBe(code)
      expect(isRefusal({ message: code })).toBe(true)
    }
  })

  test('other errors fall back to the connection detail', () => {
    expect(entryErrorMessage(new TypeError('Failed to fetch'))).toBe('Sin conexión a internet')
  })
})

describe('isRefusal', () => {
  test('a wrong PIN is a refusal, a lost connection is not', () => {
    expect(isRefusal({ message: 'pin_wrong' })).toBe(true)
    expect(isRefusal({ message: 'description_vague' })).toBe(true)
    expect(isRefusal(new TypeError('Failed to fetch'))).toBe(false)
  })
})

describe('PIN refusals (0028, #120)', () => {
  test('read from the database answer', () => {
    expect(pinRefusal({ result: 'pin_wrong', attempts_left: 2 })).toEqual({
      kind: 'pin_wrong',
      attemptsLeft: 2,
    })
    expect(pinRefusal({ result: 'account_locked', minutes_left: 7 })).toEqual({
      kind: 'account_locked',
      minutesLeft: 7,
    })
    expect(pinRefusal({ result: 'saved', id: 5 })).toBeNull()
    expect(pinRefusal(42)).toBeNull()
    expect(pinRefusal(null)).toBeNull()
  })

  test('wrong PIN: the attempts left before the block, singular and plural', () => {
    expect(pinRefusalMessage({ kind: 'pin_wrong', attemptsLeft: 2 }, true)).toBe(
      'PIN incorrecto. Le quedan 2 intentos; después, su cuenta se bloquea por 10 minutos.',
    )
    expect(pinRefusalMessage({ kind: 'pin_wrong', attemptsLeft: 1 }, true)).toBe(
      'PIN incorrecto. Le queda 1 intento; después, su cuenta se bloquea por 10 minutos.',
    )
  })

  test('blocked: the minutes left, and the notebook only where requests are registered', () => {
    expect(pinRefusalMessage({ kind: 'account_locked', minutesLeft: 10 }, true)).toBe(
      'Su cuenta está bloqueada por 3 PIN incorrectos seguidos. Intente de nuevo en 10 minutos. Mientras tanto, anote el pedido en el cuaderno.',
    )
    expect(pinRefusalMessage({ kind: 'account_locked', minutesLeft: 1 }, false)).toBe(
      'Su cuenta está bloqueada por 3 PIN incorrectos seguidos. Intente de nuevo en 1 minuto.',
    )
  })

  test('thrown as an error: a refusal, with the message for the entry screen', () => {
    const blocked = new PinRefusedError({ kind: 'account_locked', minutesLeft: 3 })
    expect(isRefusal(blocked)).toBe(true)
    expect(entryErrorMessage(blocked)).toContain('Intente de nuevo en 3 minutos. Mientras tanto')
    const wrong = new PinRefusedError({ kind: 'pin_wrong', attemptsLeft: 1 })
    expect(isRefusal(wrong)).toBe(true)
    expect(entryErrorMessage(wrong)).toMatch(/^PIN incorrecto. Le queda 1 intento/)
  })

  test('a weak new PIN (set_new_pin) can be fixed on the spot', () => {
    expect(isRefusal({ message: 'pin_weak' })).toBe(true)
    expect(entryErrorMessage({ message: 'pin_weak' })).toMatch(/^Ese PIN es muy fácil de adivinar/)
  })
})
