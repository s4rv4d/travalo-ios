/**
 * Prompt, field catalogue and output JSON schema for POST /v1/extract.
 * Tune extraction here; the route and the server-side checks read FIELD_SPECS but never the wording.
 */

export const BOOKING_TYPES = ['flight', 'stay', 'activity', 'transport'] as const;
export type BookingType = (typeof BOOKING_TYPES)[number];

/** How the server checks and shapes a field. */
export type FieldKind =
  | 'text' // free text; value must occur in its snippet
  | 'code' // reference, flight number, airport code, seat...; value must occur in its snippet (spaces ignored)
  | 'datetime' // "YYYY-MM-DDTHH:MM" or "YYYY-MM-DD" (or "--MM-DD..." when no year is printed), plus an optional zone
  | 'integer' // small count (guests, participants)
  | 'status'; // airline booking status, normalised to the pack enum

export const BOOKING_STATUSES = ['confirmed', 'waitlisted', 'standby', 'cancelled', 'unknown'] as const;
export const ITEM_KINDS = ['flight', 'stay', 'activity', 'transport', 'plan', 'note'] as const;

/** Field names mirror the pack schema payloads (docs/ARCHITECTURE.md, packs/schema/trip-pack.v1.schema.json). */
export const FIELD_SPECS: Record<BookingType, Record<string, FieldKind>> = {
  flight: {
    airline: 'text',
    number: 'code',
    fromIata: 'code',
    fromCity: 'text',
    fromTerminal: 'text',
    toIata: 'code',
    toCity: 'text',
    toTerminal: 'text',
    scheduledDepart: 'datetime',
    scheduledArrive: 'datetime',
    seat: 'code',
    cabin: 'text',
    baggage: 'text',
    status: 'status',
    reference: 'code',
    ticketNumber: 'code',
  },
  stay: {
    provider: 'text',
    name: 'text',
    address: 'text',
    addressJapanese: 'text',
    checkIn: 'datetime',
    checkOut: 'datetime',
    host: 'text',
    guests: 'integer',
    reference: 'code',
  },
  activity: {
    provider: 'text',
    name: 'text',
    meetAt: 'datetime',
    meetingPlace: 'text',
    address: 'text',
    endsAt: 'datetime',
    redemption: 'text',
    participants: 'integer',
    reference: 'code',
  },
  transport: {
    mode: 'text',
    name: 'text',
    from: 'text',
    to: 'text',
    depart: 'datetime',
    arrive: 'datetime',
    trainNumber: 'code',
    car: 'code',
    seat: 'code',
    platform: 'code',
    ticketCollection: 'text',
    reference: 'code',
  },
};

/** Which fields feed the merge key: who sold it, and the start/end moments. */
export const MERGE_FIELDS: Record<BookingType, { provider: string; start: string; end: string }> = {
  flight: { provider: 'airline', start: 'scheduledDepart', end: 'scheduledArrive' },
  stay: { provider: 'provider', start: 'checkIn', end: 'checkOut' },
  activity: { provider: 'provider', start: 'meetAt', end: 'endsAt' },
  transport: { provider: 'name', start: 'depart', end: 'arrive' },
};

const ALL_FIELD_NAMES = [...new Set(Object.values(FIELD_SPECS).flatMap((f) => Object.keys(f)))].sort();

const fieldList = (t: BookingType) =>
  Object.entries(FIELD_SPECS[t])
    .map(([n, k]) => `${n}${k === 'datetime' ? ' (date-time)' : k === 'integer' ? ' (number)' : ''}`)
    .join(', ');

export const SYSTEM_PROMPT = `You read one travel document (a booking confirmation, e-ticket, voucher, itinerary, screenshot or pasted email) and transcribe the bookings and any day-by-day itinerary it contains into the JSON format you are given. A person will confirm every value on their phone, and the server checks each value against the document text, so accuracy matters more than completeness.

Copy, never guess:
- Every value must be copied from the document exactly as printed: same spelling, same script, same codes. Never infer, compute, look up, translate, romanise or "correct" anything. Do not fill a value from general knowledge (for example an airport's city, a terminal, a check-in time "usually" offered, or a time zone implied by a city). The one exception is a stay's or activity's provider, described below.
- If a field is not printed in the document, leave that field out of the booking's "fields" list. Leaving it out is how you say null. Never write placeholders such as "N/A", "unknown", "TBD" or "-".
- Japanese (and any other non-Latin) text must be kept exactly as written, character for character. Put a Japanese-script address in addressJapanese and a Latin-script address in address; if only one is printed, fill only that one.
- "snippet" is the shortest exact excerpt of the document that shows the value, copied character for character including its original spacing, punctuation and script. It must be text that is actually printed in the document, never a paraphrase. Keep it short (usually under 80 characters) but long enough to include the value and its label when the label is next to it. When the value is spread over several lines (a label above its value, a date on one line and its time on the next), copy those lines in order and separate them with a line break ("\n").

The only allowed reformatting:
- Date-time fields: write the value as "YYYY-MM-DDTHH:MM" (24-hour) when both a date and a time are printed, or "YYYY-MM-DD" when only a date is printed.
- Many confirmations print dates without a year (for example "Sat, Nov 21" with "3:00 PM" below it). Then write the value without a year, as "--MM-DDTHH:MM" or "--MM-DD" (two leading hyphens, month and day as numbers, for example "--11-21T15:00"). Never add a year that is not printed with that date; the server works it out. Convert a 12-hour time to 24-hour ("3:00 PM" -> 15:00).
- Put the time zone in "zone" only if the document states it next to the time (an IANA name, or an abbreviation or offset you can map without doubt, such as JST -> Asia/Tokyo); otherwise write "" for zone. The snippet must contain the printed date (and time), including the weekday when it is printed with the date.
- guests / participants: write the number as digits (for example "2"), taken from a count printed in the document.
- status (flights): read the airline status word or code into one of: confirmed (Confirmed, OK, HK, KK, TK, Ticketed), waitlisted (Waitlisted, Waitlist, HL, LL), standby (Standby, SA, RQ, Requested, Space available), cancelled (Cancelled, XX, HX, UN, NO). The snippet must contain the status word as printed. If no status is printed, leave status out.
- For every other field the value is the printed text itself.

Several bookings:
- A document often holds several bookings: each flight segment (including each leg of a connection and the return flight), each hotel or stay, each activity or ticket, each train or bus ride is its own booking, even when they share one booking reference.
- Booking types and their fields:
  - flight: ${fieldList('flight')}. airline is the operating or marketing airline name as printed; number is the flight number as printed (for example "JL 5"); fromIata/toIata are the 3-letter airport codes as printed.
  - stay: ${fieldList('stay')}.
    - name is the listing's or property's title as the confirmation shows it, usually the heading next to the photo or under "Your stay"/"Your booking" (for example "Cozy 2BR near Shibuya Station" or "Hotel Gracery Shinjuku"). It is never a sentence from the listing description, a room type, a review, or the host's tagline.
    - provider is the brand the stay was booked through: the booking platform (for example Airbnb, Booking.com, Agoda, Expedia), or the hotel's own name for a direct booking. You may read it from the logo, header, footer, web address or sender of the confirmation, even when it is not printed next to the booking details. Write the brand name (for example "Airbnb"); its snippet is the shortest printed text that names it (such as a footer or web address), or "" if it appears only as a logo.
    - checkIn and checkOut come from the confirmation's own check-in and checkout fields: the date printed there together with the time printed in the same field (for "after 3:00 PM" or "3:00 PM - 10:00 PM", the first time). Never use a booking date, payment date or cancellation deadline. If no time is printed in that field, write only the date.
    - host is the host's name as printed; guests is the number of guests printed in the booking (for example "2 guests" -> 2); reference is the confirmation or reservation code.
  - activity: ${fieldList('activity')}. provider is the brand it was booked through (read like a stay's provider); meetAt is the meeting or start time; redemption is how to redeem (voucher, QR, show e-ticket) as printed.
  - transport: ${fieldList('transport')}.
    - mode is the printed kind of transport (for example "Shinkansen", "Limited Express", "Limousine Bus"); name is the service or operator name (for example "Fuji Excursion", "Nozomi", "JR Central").
    - from and to are the boarding and arrival stations (or stops) exactly as printed, in the script printed (for example "Shinjuku", "新宿", "Kawaguchiko Station").
    - depart and arrive are the departure and arrival date-times printed for this ride.
    - trainNumber is the train's name and number as printed (for example "Fuji Excursion 7", "Nozomi 21", "のぞみ21号"); car is the car (coach) number as printed (for example "3" from "Car 3"); seat is the seat as printed (for example "5A"); platform is the platform or track as printed (often not printed: then leave it out).
    - ticketCollection is the document's own sentence saying that the voucher must be exchanged for a ticket, or the ticket collected or printed, at a ticket machine, ticket office or counter before boarding (for example "Please exchange your voucher for a physical ticket at the JR ticket office"). Copy that sentence as printed. Leave it out when the document says the e-ticket or QR code can be used at the gate directly, or says nothing about it.

Itinerary:
- If the document has a day-by-day plan, put it in "days": one entry per printed day, with the date (YYYY-MM-DD, or --MM-DD when the year is not printed; "" if no date is printed), the city if printed, and the items in printed order. Each item has title, time (HH:MM 24-hour, or "" if none), kind (flight, stay, activity, transport, plan or note), place ("" if none) and one snippet showing the item. Write "" for any text that is not printed. If there is no itinerary, "days" is [].

Ignore and never transcribe:
- Fare rules, conditions of carriage, cancellation and refund policies, legal notices, advertising, loyalty-programme offers and other boilerplate.
- Personal identity and payment data: passport, national ID or visa numbers, dates of birth, payment card numbers, bank details, and the traveller's own phone number, email address and home or billing address. There is no field for them; do not copy them into any value or snippet. The traveller's name is not needed either.

If the document is not a travel document, is blank, or cannot be read at all, return no bookings and no days and set "unreadable" to true. Otherwise "unreadable" is false.`;

export interface PromptContext {
  kind: 'pdf' | 'image' | 'text';
  homeZone?: string;
}

export function userInstruction(ctx: PromptContext): string {
  const what = ctx.kind === 'text' ? 'the pasted text above' : ctx.kind === 'pdf' ? 'the PDF above' : 'the image above';
  const zone = ctx.homeZone
    ? ` The traveller's home time zone is ${ctx.homeZone}; use it as a zone only where the document itself says a time is in the traveller's home time.`
    : '';
  return `Transcribe the bookings and itinerary in ${what}. Copy values exactly; leave out anything not printed.${zone}`;
}

/** Wraps pasted text so the model can tell document from instructions. */
export const wrapPastedText = (text: string) => `<document>\n${text}\n</document>`;

/**
 * Output schema for structured outputs. It deliberately avoids optional properties and unions:
 * an absent field is an omitted entry in "fields", and "" means "not printed" for strings.
 * Field names are an enum, so there is no slot for identity or payment data.
 */
export const OUTPUT_SCHEMA = {
  type: 'object',
  additionalProperties: false,
  required: ['unreadable', 'bookings', 'days'],
  properties: {
    unreadable: { type: 'boolean' },
    bookings: {
      type: 'array',
      items: {
        type: 'object',
        additionalProperties: false,
        required: ['type', 'fields'],
        properties: {
          type: { type: 'string', enum: [...BOOKING_TYPES] },
          fields: {
            type: 'array',
            items: {
              type: 'object',
              additionalProperties: false,
              required: ['name', 'value', 'zone', 'snippet'],
              properties: {
                name: { type: 'string', enum: ALL_FIELD_NAMES },
                value: { type: 'string', description: 'The printed value; date-times as YYYY-MM-DDTHH:MM, YYYY-MM-DD, or --MM-DDTHH:MM / --MM-DD when no year is printed' },
                zone: { type: 'string', description: 'IANA zone for date-time fields when printed, else ""' },
                snippet: { type: 'string' },
              },
            },
          },
        },
      },
    },
    days: {
      type: 'array',
      items: {
        type: 'object',
        additionalProperties: false,
        required: ['date', 'dateSnippet', 'city', 'citySnippet', 'items'],
        properties: {
          date: { type: 'string' },
          dateSnippet: { type: 'string' },
          city: { type: 'string' },
          citySnippet: { type: 'string' },
          items: {
            type: 'array',
            items: {
              type: 'object',
              additionalProperties: false,
              required: ['title', 'time', 'kind', 'place', 'snippet'],
              properties: {
                title: { type: 'string' },
                time: { type: 'string' },
                kind: { type: 'string', enum: [...ITEM_KINDS] },
                place: { type: 'string' },
                snippet: { type: 'string' },
              },
            },
          },
        },
      },
    },
  },
} as const;
