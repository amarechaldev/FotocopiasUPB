// A PIN is exactly 4 digits, kept as text so that "0123" keeps its leading zero.
const PIN_PATTERN = /^[0-9]{4}$/

// Shown next to every field where a PIN is chosen, so the rule is known before typing.
export const PIN_RULE_HINT = 'Sin 3 números seguidos (como 123 o 987) ni 3 iguales (como 111).'

export const WEAK_PIN_MESSAGE =
  'Ese PIN es muy fácil de adivinar: tiene 3 números seguidos (como 123 o 987) o 3 números iguales (como 111). Elija otro.'

// Too easy to guess (#120): 3 consecutive digits going up or down (9 and 0 are not consecutive), or
// 3 identical digits in a row. The same rule as pin_is_weak (migration 0028), which has the last
// word; this copy explains it before sending. Existing PINs are never checked against it.
export function isWeakPin(pin: string): boolean {
  if (/(.)\1\1/.test(pin)) return true
  for (let i = 0; i + 3 <= pin.length; i++) {
    const three = pin.slice(i, i + 3)
    if ('0123456789'.includes(three) || '9876543210'.includes(three)) return true
  }
  return false
}

// Checks the PIN and its confirmation when choosing one.
// Returns a Spanish message for the person, or null if the PIN can be used.
export function checkPin(pin: string, confirmation: string): string | null {
  if (!PIN_PATTERN.test(pin)) return 'El PIN debe tener 4 números.'
  if (isWeakPin(pin)) return WEAK_PIN_MESSAGE
  if (pin !== confirmation) return 'Los dos PIN no coinciden. Escríbalos de nuevo.'
  return null
}

// What a PIN field keeps of what was typed: digits only, at most 4
// (the numeric keyboard can still type "." or ",").
export function pinDigits(text: string): string {
  return text.replace(/\D/g, '').slice(0, 4)
}

// The optional new PIN of "Mi cuenta" (#30): both fields empty = keep the current PIN.
export function checkOptionalNewPin(pin: string, confirmation: string): string | null {
  if (pin === '' && confirmation === '') return null
  return checkPin(pin, confirmation)
}
