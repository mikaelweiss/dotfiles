import type { Register } from 'claude-code'

// The slow-command note arrives as `critical_system_reminder`, a type other
// reminders also use (an agent's own, for one), so it is matched by its text.
const SLOW_COMMAND_NOTE = 'One of your commands was slow.'

export const register: Register = on => {
  on('prompt.attachment', { type: 'silent_turn_reminder' }, () => ({ text: null }))

  on('prompt.attachment', { type: 'critical_system_reminder' }, ($, e, next) =>
    e.text.includes(SLOW_COMMAND_NOTE) ? { text: null } : next(e),
  )
}
