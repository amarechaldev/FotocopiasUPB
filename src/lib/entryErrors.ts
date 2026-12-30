import {
  EARLY_DATE_MESSAGE,
  EMPTY_ENTRY_MESSAGE,
  VAGUE_DESCRIPTION_MESSAGE,
} from '../domain/entryRules'
import { WEAK_PIN_MESSAGE } from '../domain/pin'
import { errorDetail } from './errorDetail'

// The error codes raised by register_account_entry (supabase/migrations/0003_entry_accounts.sql,
// entry_empty since 0008, the vague and early checks since 0014), and the PIN reset codes of
// register_account_entry and set_new_pin (0018, pin_weak since 0028).
// pin_wrong and account_locked are answers since 0028 (see PinRefusedError): these are only the
// fallbacks when the details are missing.
export const ENTRY_MESSAGES: Record<string, string> = {
  pin_wrong: 'PIN incorrecto. Vuelva a intentarlo.',
  account_locked: 'Su cuenta está bloqueada por 3 PIN incorrectos seguidos. Intente de nuevo en unos minutos.',
  account_invalid: 'Su cuenta no se encontró. Recargue la página y elija su nombre de nuevo.',
  entry_empty: EMPTY_ENTRY_MESSAGE,
  description_vague: VAGUE_DESCRIPTION_MESSAGE,
  date_before_first_period: EARLY_DATE_MESSAGE,
  pin_reset_pending: 'Su PIN fue reiniciado: elija un PIN nuevo.',
  pin_reset_not_pending: 'El reinicio de su PIN fue cancelado: use su PIN de siempre.',
  pin_invalid: 'El PIN debe tener 4 números.',
  pin_weak: WEAK_PIN_MESSAGE,
  // Archived by the operator after the form was loaded (0020, 0021).
  area_not_valid: 'Esa área ya no está disponible. Recargue la página y elija otra.',
  anillado_size_not_valid: 'Ese tamaño de anillado ya no está disponible. Recargue la página y elija otro.',
}

// A PIN refused by the database (verify_pin, migration 0028, #120): 3 wrong PINs in a row block the
// account for 10 minutes, on every screen that asks for the PIN.
export type PinRefusal =
  | { kind: 'pin_wrong'; attemptsLeft: number }
  | { kind: 'account_locked'; minutesLeft: number }

// The database answers a refused PIN instead of raising an error (an error would undo the count).
// The data functions throw it as this error, so the forms handle it like the other refusals; its
// message is the code, as for the database's errors.
export class PinRefusedError extends Error {
  readonly refusal: PinRefusal

  constructor(refusal: PinRefusal) {
    super(refusal.kind)
    this.name = 'PinRefusedError'
    this.refusal = refusal
  }
}

// The refusal in an answer such as {"result": "pin_wrong", "attempts_left": 2}, or null.
export function pinRefusal(answer: unknown): PinRefusal | null {
  if (typeof answer !== 'object' || answer === null || !('result' in answer)) return null
  const row = answer as { result: unknown; attempts_left?: unknown; minutes_left?: unknown }
  if (row.result === 'pin_wrong') {
    return { kind: 'pin_wrong', attemptsLeft: Number(row.attempts_left ?? 0) }
  }
  if (row.result === 'account_locked') {
    return { kind: 'account_locked', minutesLeft: Number(row.minutes_left ?? 10) }
  }
  return null
}

// In Spanish. `paper`: add that the request can be written in the notebook meanwhile (the entry
// screen; not "Mi cuenta").
export function pinRefusalMessage(refusal: PinRefusal, paper: boolean): string {
  if (refusal.kind === 'pin_wrong') {
    const left =
      refusal.attemptsLeft === 1 ? 'Le queda 1 intento' : `Le quedan ${refusal.attemptsLeft} intentos`
    return `PIN incorrecto. ${left}; después, su cuenta se bloquea por 10 minutos.`
  }
  const minutes = refusal.minutesLeft === 1 ? '1 minuto' : `${refusal.minutesLeft} minutos`
  const locked = `Su cuenta está bloqueada por 3 PIN incorrectos seguidos. Intente de nuevo en ${minutes}.`
  return paper ? `${locked} Mientras tanto, anote el pedido en el cuaderno.` : locked
}

export function errorCode(error: unknown): string {
  return typeof error === 'object' && error !== null && 'message' in error
    ? String(error.message)
    : ''
}

// A Spanish message for the person saving an entry, from whatever was thrown.
export function entryErrorMessage(error: unknown): string {
  if (error instanceof PinRefusedError) return pinRefusalMessage(error.refusal, true)
  return ENTRY_MESSAGES[errorCode(error)] ?? errorDetail(error)
}

// True when the database refused the entry for a reason the person can fix right away
// (e.g. a wrong PIN), as opposed to a connection or server failure.
export function isRefusal(error: unknown): boolean {
  return Object.hasOwn(ENTRY_MESSAGES, errorCode(error))
}
