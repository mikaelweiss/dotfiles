import { expect, test } from 'claude-code/testing'
import type { On } from 'claude-code'

const passThrough = (on: On) => on('prompt.attachment', (_, e) => ({ text: e.text }))

const attachment = (type: string, text: string) => ({ type, text, origin: { kind: 'engine' } }) as const

test('drops the two reminders and nothing else', async ($, on) => {
  passThrough(on)

  const read = async (type: string, text: string) => (await $.prompt.attachment(attachment(type, text))).text

  expect(await read('silent_turn_reminder', "The user hasn't heard from you in a while")).toBe(null)
  expect(await read('critical_system_reminder', 'One of your commands was slow. From now on')).toBe(null)
  expect(await read('critical_system_reminder', 'Never edit files.')).toBe('Never edit files.')
  expect(await read('total_tokens_reminder', 'One of your commands was slow.')).toBe('One of your commands was slow.')
})
