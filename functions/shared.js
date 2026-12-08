// Small pieces used by more than one part of the server: the core (mcp.js,
// assistant.js) and the paid sections (inventory.js, inv_assistant.js),
// which re-export them so older imports keep working.

/** The model Ask Claude and Claude in Inventory use. */
export const ASSIST_MODEL = 'claude-opus-5-5';
/** Questions one person may ask in a day. */
export const ASK_PER_DAY = 80;
/** For the whole company, so a runaway week can't run up the Anthropic bill. */
export const ORG_ASK_PER_DAY = 400;

/** Two decimals: feet of wire are fractional, and floats must not drift. */
export const q2 = (n) => Math.round((Number(n) || 0) * 100) / 100;

/** Start of [day] ('YYYY-MM-DD') in [tz], as a Date (daylight time aware). */
export function dayStart(day, tz) {
  const [y, m, d] = day.split('-').map(Number);
  const guess = Date.UTC(y, m - 1, d, 12);
  // The zone's offset at noon that day, then midnight local.
  const parts = Object.fromEntries(new Intl.DateTimeFormat('en-US', {
    timeZone: tz, hourCycle: 'h23', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit',
  }).formatToParts(new Date(guess)).map((x) => [x.type, x.value]));
  const local = Date.UTC(+parts.year, +parts.month - 1, +parts.day, +parts.hour, +parts.minute);
  const offset = local - guess;
  return new Date(Date.UTC(y, m - 1, d) - offset);
}
