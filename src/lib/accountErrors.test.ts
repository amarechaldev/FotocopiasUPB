import { describe, expect, test } from 'vitest'
import { accountErrorMessage, isOwnAccountRefusal, ownAccountErrorMessage } from './accountErrors'
import { PinRefusedError } from './entryErrors'

describe('accountErrorMessage', () => {
  test('duplicate name asks to add something to it', () => {
    expect(accountErrorMessage({ message: 'name_taken', code: 'P0001' })).toMatch(
      /^Ya existe una cuenta con ese nombre/,
    )
  })

  test('every code from create_account has a Spanish message', () => {
    for (const code of [
      'name_required',
      'pin_invalid',
      'areas_required',
      'area_invalid',
      'default_invalid',
      'name_taken',
    ]) {
      expect(accountErrorMessage({ message: code })).not.toBe(code)
    }
  })

  test('connection problems use the usual messages', () => {
    expect(accountErrorMessage({ message: 'TypeError: Failed to fetch' })).toBe(
      'Sin conexión a internet',
    )
  })

  test('unknown errors keep their detail', () => {
    expect(accountErrorMessage({ message: 'something else' })).toBe('something else')
  })
})

describe('ownAccountErrorMessage', () => {
  test('every code from check_own_pin and update_own_account has a Spanish message', () => {
    for (const code of [
      'pin_wrong',
      'account_invalid',
      'pin_reset_pending',
      'pin_invalid',
      'name_required',
      'areas_required',
      'area_invalid',
      'default_invalid',
      'name_taken',
    ]) {
      expect(ownAccountErrorMessage({ message: code })).not.toBe(code)
    }
  })

  test('the login messages are the entry screen ones', () => {
    expect(ownAccountErrorMessage({ message: 'pin_wrong' })).toBe(
      'PIN incorrecto. Vuelva a intentarlo.',
    )
  })

  test('connection problems use the usual messages', () => {
    expect(ownAccountErrorMessage(new TypeError('Failed to fetch'))).toBe('Sin conexión a internet')
  })
})

describe('PIN security (0028, #120)', () => {
  test('a weak PIN is explained when creating an account or changing it in Mi cuenta', () => {
    expect(accountErrorMessage({ message: 'pin_weak' })).toMatch(/^Ese PIN es muy fácil de adivinar/)
    expect(ownAccountErrorMessage({ message: 'pin_weak' })).toMatch(/^Ese PIN es muy fácil de adivinar/)
    expect(isOwnAccountRefusal({ message: 'pin_weak' })).toBe(true)
  })

  test('Mi cuenta: a blocked account gets the minutes, without the notebook', () => {
    const blocked = new PinRefusedError({ kind: 'account_locked', minutesLeft: 4 })
    expect(isOwnAccountRefusal(blocked)).toBe(true)
    expect(ownAccountErrorMessage(blocked)).toBe(
      'Su cuenta está bloqueada por 3 PIN incorrectos seguidos. Intente de nuevo en 4 minutos.',
    )
  })
})
