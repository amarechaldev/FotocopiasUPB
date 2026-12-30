import { describe, expect, test } from 'vitest'
import { WEAK_PIN_MESSAGE, checkOptionalNewPin, checkPin, isWeakPin, pinDigits } from './pin'

describe('checkPin', () => {
  test('4 digits, typed twice', () => {
    expect(checkPin('1357', '1357')).toBeNull()
  })

  test('leading zero is kept', () => {
    expect(checkPin('0246', '0246')).toBeNull()
  })

  test('too short or too long', () => {
    expect(checkPin('135', '135')).toBe('El PIN debe tener 4 números.')
    expect(checkPin('13579', '13579')).toBe('El PIN debe tener 4 números.')
  })

  test('not only digits', () => {
    expect(checkPin('13a7', '13a7')).toBe('El PIN debe tener 4 números.')
    expect(checkPin(' 1357', ' 1357')).toBe('El PIN debe tener 4 números.')
  })

  test('too easy to guess', () => {
    expect(checkPin('1234', '1234')).toBe(WEAK_PIN_MESSAGE)
  })

  test('confirmation differs', () => {
    expect(checkPin('1357', '1375')).toBe('Los dos PIN no coinciden. Escríbalos de nuevo.')
  })

  test('the format is checked first, then weakness, then the match', () => {
    expect(checkPin('12', '34')).toBe('El PIN debe tener 4 números.')
    expect(checkPin('1111', '2468')).toBe(WEAK_PIN_MESSAGE)
  })
})

describe('isWeakPin', () => {
  test('3 consecutive digits going up or down, anywhere', () => {
    for (const pin of ['1234', '0123', '5123', '8762', '9876', '4321', '7890', '0987', '9012']) {
      expect(isWeakPin(pin), pin).toBe(true)
    }
  })

  test('3 identical digits in a row', () => {
    for (const pin of ['0000', '2111', '1112', '5550']) {
      expect(isWeakPin(pin), pin).toBe(true)
    }
  })

  test('9 and 0 are not consecutive; pairs and patterns without 3 in a row are allowed', () => {
    for (const pin of ['1357', '8901', '9035', '1212', '1122', '2580', '1243', '0102']) {
      expect(isWeakPin(pin), pin).toBe(false)
    }
  })
})

describe('pinDigits', () => {
  test('keeps digits only, at most 4', () => {
    expect(pinDigits('12.3,45')).toBe('1234')
    expect(pinDigits('0a1')).toBe('01')
  })
})

describe('checkOptionalNewPin', () => {
  test('both empty: keep the current PIN', () => {
    expect(checkOptionalNewPin('', '')).toBeNull()
  })

  test('otherwise, the same checks as a new PIN', () => {
    expect(checkOptionalNewPin('1357', '1357')).toBeNull()
    expect(checkOptionalNewPin('1357', '')).toBe('Los dos PIN no coinciden. Escríbalos de nuevo.')
    expect(checkOptionalNewPin('', '1357')).toBe('El PIN debe tener 4 números.')
    expect(checkOptionalNewPin('12', '12')).toBe('El PIN debe tener 4 números.')
    expect(checkOptionalNewPin('2111', '2111')).toBe(WEAK_PIN_MESSAGE)
  })
})
