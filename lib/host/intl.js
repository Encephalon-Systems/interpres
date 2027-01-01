// Intl (ECMA-402), as much as the programs run here need: locale tags,
// DateTimeFormat (styles and the common fields, in any zone this system
// has), RelativeTimeFormat, NumberFormat and PluralRules, for English
// (en-US conventions, and en-GB's where they differ). Another language
// falls back to en-US's words: see NOTES.md.

const g = globalThis;
const zone_offset = g.__interpres_zone_offset;   //  minutes east of UTC at t, or undefined
delete g.__interpres_zone_offset;
const LOCAL_ZONE = g.__interpres_local_zone ?? 'UTC';   //  the system's zone's name
delete g.__interpres_local_zone;

// ------------------------------------------------------------ locales
const TAG = /^([a-z]{2,3}|[a-z]{5,8})(-[a-z]{4})?(-([a-z]{2}|\d{3}))?((-([a-z0-9]{5,8}|\d[a-z0-9]{3}))*)((-[a-wy-z0-9](-[a-z0-9]{2,8})+)*)(-x(-[a-z0-9]{1,8})+)?$/i;

function canonical(tag) {
  if (typeof tag !== 'string' && !(typeof tag === 'object' && tag !== null)) throw new TypeError('Language ID should be string or object.');
  const t = String(tag);
  if (!TAG.test(t)) throw new RangeError(`Invalid language tag: ${t}`);
  return t.split('-').map((p, i) => {
    if (i === 0) return p.toLowerCase();
    if (p.length === 4 && /^[a-z]+$/i.test(p)) return p[0].toUpperCase() + p.slice(1).toLowerCase();
    if (p.length === 2 || (p.length === 3 && /^\d+$/.test(p))) return p.toUpperCase();
    return p.toLowerCase();
  }).join('-');
}

function canonical_list(locales) {
  if (locales === undefined) return [];
  const list = typeof locales === 'string' || !(Symbol.iterator in Object(locales)) ? [locales] : [...locales];
  const out = [];
  for (const l of list) {
    const c = canonical(l);
    if (!out.includes(c)) out.push(c);
  }
  return out;
}

const DEFAULT_LOCALE = 'en-US';
// The conventions used: en-GB's for the British English family, else en-US's.
const GB = new Set(['GB', 'IE', 'AU', 'NZ', 'IN', 'ZA', 'SG', 'HK', 'MT']);
function resolve_locale(locales) {
  const list = canonical_list(locales);
  const l = list[0] ?? DEFAULT_LOCALE;
  const region = l.split('-').find((p, i) => i > 0 && /^[A-Z]{2}$/.test(p));
  return { locale: l, gb: l.startsWith('en') && region !== undefined && GB.has(region) };
}

// --------------------------------------------------------------- zones
const UTC_NAMES = new Set(['UTC', 'ETC/UTC', 'ETC/GMT', 'GMT', 'ETC/UCT', 'UCT', 'ETC/ZULU', 'ZULU', 'ETC/UNIVERSAL', 'UNIVERSAL']);

function check_zone(z) {
  const s = String(z);
  if (UTC_NAMES.has(s.toUpperCase())) return 'UTC';
  if (/^[+-]\d{2}(:?\d{2})?$/.test(s)) return s;
  if (zone_offset(s, Date.now()) === undefined) throw new RangeError(`Invalid time zone specified: ${s}`);
  return s;
}

// Minutes east of UTC in zone at t (the local zone when zone is undefined).
function offset_in(zone, t) {
  if (zone === undefined) return -new Date(t).getTimezoneOffset();
  if (zone === 'UTC') return 0;
  const m = /^([+-])(\d{2}):?(\d{2})?$/.exec(zone);
  if (m) return (m[1] === '-' ? -1 : 1) * (Number(m[2]) * 60 + Number(m[3] ?? 0));
  return zone_offset(zone, t);
}

// Daylight saving time at t: more ahead than in the zone's winter.
function is_dst(zone, t) {
  const y = new Date(t).getUTCFullYear();
  const jan = offset_in(zone, Date.UTC(y, 0, 1));
  const jul = offset_in(zone, Date.UTC(y, 6, 1));
  return jan !== jul && offset_in(zone, t) === Math.max(jan, jul);
}

const LONG_NAMES = {
  'America/New_York': ['Eastern', 'EST', 'EDT'], 'America/Detroit': ['Eastern', 'EST', 'EDT'], 'America/Toronto': ['Eastern', 'EST', 'EDT'],
  'America/Chicago': ['Central', 'CST', 'CDT'], 'America/Winnipeg': ['Central', 'CST', 'CDT'],
  'America/Denver': ['Mountain', 'MST', 'MDT'], 'America/Phoenix': ['Mountain', 'MST', 'MDT'], 'America/Edmonton': ['Mountain', 'MST', 'MDT'],
  'America/Los_Angeles': ['Pacific', 'PST', 'PDT'], 'America/Vancouver': ['Pacific', 'PST', 'PDT'],
  'America/Anchorage': ['Alaska', 'AKST', 'AKDT'], 'Pacific/Honolulu': ['Hawaii-Aleutian', 'HST', 'HDT'],
  'Europe/London': ['GMT', 'GMT', 'BST'], 'Europe/Dublin': ['GMT', 'GMT', 'IST'],
  'Europe/Paris': ['Central European'], 'Europe/Berlin': ['Central European'], 'Europe/Madrid': ['Central European'],
  'Europe/Rome': ['Central European'], 'Europe/Amsterdam': ['Central European'], 'Europe/Brussels': ['Central European'],
  'Europe/Vienna': ['Central European'], 'Europe/Stockholm': ['Central European'], 'Europe/Oslo': ['Central European'],
  'Europe/Copenhagen': ['Central European'], 'Europe/Warsaw': ['Central European'], 'Europe/Prague': ['Central European'],
  'Europe/Zurich': ['Central European'], 'Europe/Athens': ['Eastern European'], 'Europe/Helsinki': ['Eastern European'],
  'Europe/Kiev': ['Eastern European'], 'Europe/Kyiv': ['Eastern European'], 'Europe/Lisbon': ['Western European'],
  'Europe/Moscow': ['Moscow'],
  'Asia/Tokyo': ['Japan'], 'Asia/Seoul': ['Korean'], 'Asia/Shanghai': ['China'], 'Asia/Hong_Kong': ['Hong Kong'],
  'Asia/Kolkata': ['India'], 'Asia/Calcutta': ['India'], 'Asia/Singapore': ['Singapore'], 'Asia/Dubai': ['Gulf'],
  'Australia/Sydney': ['Australian Eastern'], 'Australia/Melbourne': ['Australian Eastern'], 'Australia/Brisbane': ['Australian Eastern'],
  'Australia/Perth': ['Australian Western'], 'Australia/Adelaide': ['Australian Central'],
  'Pacific/Auckland': ['New Zealand'],
};
const EUROPEAN = /European$/;

function gmt(off, long) {
  if (off === 0) return 'GMT';
  const s = off < 0 ? '-' : '+';
  const a = Math.abs(off);
  const h = Math.floor(a / 60);
  const m = a % 60;
  if (long) return `GMT${s}${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}`;
  return `GMT${s}${h}${m ? ':' + String(m).padStart(2, '0') : ''}`;
}

function zone_label(zone, t, style, gb, local_name) {
  const name = zone ?? local_name;
  const off = offset_in(zone, t);
  if (name === 'UTC') return style === 'long' ? 'Coordinated Universal Time' : 'UTC';
  const info = LONG_NAMES[name];
  const dst = is_dst(zone, t);
  if (style === 'long') {
    if (!info) return gmt(off, true);
    if (info[0] === 'GMT') return dst ? (name === 'Europe/Dublin' ? 'Irish Standard Time' : 'British Summer Time') : 'Greenwich Mean Time';
    const std = EUROPEAN.test(info[0]) ? 'Standard' : 'Standard';
    return `${info[0]} ${dst ? (EUROPEAN.test(info[0]) ? 'Summer' : 'Daylight') : std} Time`;
  }
  if (info && info.length === 3) {
    if (info[0] === 'GMT' && gb) return dst ? info[2] : 'GMT';
    if (!gb && info[0] !== 'GMT') return dst ? info[2] : info[1];
  }
  return gmt(off, false);
}

// ------------------------------------------------------------ dates
const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
const DAYS = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
const STYLES = ['full', 'long', 'medium', 'short'];
const pad2 = (n) => String(n).padStart(2, '0');

const FIELDS = ['weekday', 'era', 'year', 'month', 'day', 'dayPeriod', 'hour', 'minute', 'second', 'fractionalSecondDigits', 'timeZoneName'];

class DateTimeFormat {
  #o;
  constructor(locales, options = {}) {
    const { locale, gb } = resolve_locale(locales);
    const o = Object(options);
    const pick = (k, allowed) => {
      const v = o[k];
      if (v === undefined) return undefined;
      const s = String(v);
      if (allowed && !allowed.includes(s)) throw new RangeError(`Value ${s} out of range for Intl.DateTimeFormat options property ${k}`);
      return s;
    };
    const r = {
      locale, gb,
      dateStyle: pick('dateStyle', STYLES), timeStyle: pick('timeStyle', STYLES),
      timeZone: o.timeZone === undefined ? undefined : check_zone(o.timeZone),
      hour12: o.hour12 === undefined ? undefined : Boolean(o.hour12),
      weekday: pick('weekday', ['long', 'short', 'narrow']), era: pick('era', ['long', 'short', 'narrow']),
      year: pick('year', ['numeric', '2-digit']), month: pick('month', ['numeric', '2-digit', 'long', 'short', 'narrow']),
      day: pick('day', ['numeric', '2-digit']), hour: pick('hour', ['numeric', '2-digit']),
      minute: pick('minute', ['numeric', '2-digit']), second: pick('second', ['numeric', '2-digit']),
      timeZoneName: pick('timeZoneName', ['long', 'short', 'shortOffset', 'longOffset', 'shortGeneric', 'longGeneric']),
    };
    const has_field = FIELDS.some((k) => r[k] !== undefined);
    if ((r.dateStyle || r.timeStyle) && has_field) throw new TypeError(`Can't set option ${FIELDS.find((k) => r[k] !== undefined)} when ${r.dateStyle ? 'dateStyle' : 'timeStyle'} is used`);
    if (!r.dateStyle && !r.timeStyle && !has_field) {
      r.year = 'numeric'; r.month = 'numeric'; r.day = 'numeric';
    }
    this.#o = r;
  }
  static supportedLocalesOf(l) { return canonical_list(l); }
  resolvedOptions() {
    const r = this.#o;
    const out = { locale: r.locale, calendar: 'gregory', numberingSystem: 'latn', timeZone: r.timeZone ?? LOCAL_ZONE };
    for (const k of ['hour12', 'weekday', 'era', 'year', 'month', 'day', 'hour', 'minute', 'second', 'timeZoneName', 'dateStyle', 'timeStyle']) if (r[k] !== undefined) out[k] = r[k];
    return out;
  }
  get format() {
    return (d) => this.#format(d === undefined ? Date.now() : d);
  }
  formatToParts(d) { return [{ type: 'literal', value: this.#format(d === undefined ? Date.now() : d) }]; }
  #format(d) {
    const t = typeof d === 'number' ? d : d instanceof Date ? d.getTime() : Number(d);
    if (!Number.isFinite(t)) throw new RangeError('Invalid time value');
    const r = this.#o;
    const off = offset_in(r.timeZone, t);
    const L = new Date(t + off * 60_000);
    const Y = L.getUTCFullYear(), M = L.getUTCMonth(), D = L.getUTCDate(), W = L.getUTCDay();
    const h = L.getUTCHours(), mi = L.getUTCMinutes(), s = L.getUTCSeconds();
    const h12 = r.hour12 ?? !r.gb;
    const clock = (with_seconds) => {
      const mm = pad2(mi) + (with_seconds ? ':' + pad2(s) : '');
      if (h12) return `${h % 12 === 0 ? 12 : h % 12}:${mm} ${h < 12 ? 'AM' : 'PM'}`;
      return `${pad2(h)}:${mm}`;
    };
    if (r.dateStyle || r.timeStyle) {
      let date = '';
      if (r.dateStyle) {
        switch (r.dateStyle) {
          case 'full': date = r.gb ? `${DAYS[W]}, ${D} ${MONTHS[M]} ${Y}` : `${DAYS[W]}, ${MONTHS[M]} ${D}, ${Y}`; break;
          case 'long': date = r.gb ? `${D} ${MONTHS[M]} ${Y}` : `${MONTHS[M]} ${D}, ${Y}`; break;
          case 'medium': date = r.gb ? `${D} ${MONTHS[M].slice(0, 3)} ${Y}` : `${MONTHS[M].slice(0, 3)} ${D}, ${Y}`; break;
          default: date = r.gb ? `${pad2(D)}/${pad2(M + 1)}/${Y}` : `${M + 1}/${D}/${String(Y % 100).padStart(2, '0')}`;
        }
      }
      let time = '';
      if (r.timeStyle) {
        time = clock(r.timeStyle !== 'short');
        if (r.timeStyle === 'full') time += ' ' + zone_label(r.timeZone, t, 'long', r.gb, LOCAL_ZONE);
        if (r.timeStyle === 'long') time += ' ' + zone_label(r.timeZone, t, 'short', r.gb, LOCAL_ZONE);
      }
      if (!date) return time;
      if (!time) return date;
      return date + (r.dateStyle === 'full' || r.dateStyle === 'long' ? ' at ' : ', ') + time;
    }
    // Fields.
    const parts = [];
    const num = (v, style) => (style === '2-digit' ? pad2(v % 100) : String(v));
    let date = '';
    if (r.month && ['long', 'short', 'narrow'].includes(r.month)) {
      const mn = r.month === 'long' ? MONTHS[M] : r.month === 'short' ? MONTHS[M].slice(0, 3) : MONTHS[M][0];
      const dd = r.day ? num(D, r.day) : '';
      if (r.gb) date = [dd, mn, r.year ? num(Y, r.year) : ''].filter(Boolean).join(' ');
      else date = [mn + (dd ? ' ' + dd : ''), r.year ? num(Y, r.year) : ''].filter(Boolean).join(', ');
    } else if (r.year || r.month || r.day) {
      const f = [];
      if (r.gb) { if (r.day) f.push(r.day === '2-digit' || r.month ? pad2(D) : String(D)); if (r.month) f.push(r.month === '2-digit' || r.day ? pad2(M + 1) : String(M + 1)); }
      else { if (r.month) f.push(num(M + 1, r.month)); if (r.day) f.push(num(D, r.day)); }
      if (r.year) f.push(num(Y, r.year));
      date = f.join('/');
    }
    if (r.weekday) {
      const wd = r.weekday === 'long' ? DAYS[W] : r.weekday === 'short' ? DAYS[W].slice(0, 3) : DAYS[W][0];
      date = date ? `${wd}, ${date}` : wd;
    }
    if (date) parts.push(date);
    if (r.hour || r.minute || r.second) {
      let tm;
      if (r.hour) {
        const hh = h12 ? String(h % 12 === 0 ? 12 : h % 12) : (r.hour === '2-digit' || r.minute ? pad2(h) : String(h));
        tm = (h12 && r.hour === '2-digit') ? pad2(Number(hh)) : hh;
        if (r.minute) tm += ':' + pad2(mi);
        if (r.second) tm += ':' + pad2(s);
        if (h12) tm += ' ' + (h < 12 ? 'AM' : 'PM');
      } else {
        tm = [r.minute ? String(mi) : '', r.second ? pad2(s) : ''].filter(Boolean).join(':');
      }
      if (r.timeZoneName) tm += ' ' + zone_label(r.timeZone, t, r.timeZoneName.startsWith('long') ? 'long' : 'short', r.gb, LOCAL_ZONE);
      parts.push(tm);
    }
    return parts.join(', ');
  }
  get [Symbol.toStringTag]() { return 'Intl.DateTimeFormat'; }
}

// ---------------------------------------------------- relative times
const UNITS = ['second', 'minute', 'hour', 'day', 'week', 'month', 'quarter', 'year'];
const AUTO = {
  second: { 0: 'now' }, minute: { 0: 'this minute' }, hour: { 0: 'this hour' },
  day: { '-1': 'yesterday', 0: 'today', 1: 'tomorrow' },
  week: { '-1': 'last week', 0: 'this week', 1: 'next week' },
  month: { '-1': 'last month', 0: 'this month', 1: 'next month' },
  quarter: { '-1': 'last quarter', 0: 'this quarter', 1: 'next quarter' },
  year: { '-1': 'last year', 0: 'this year', 1: 'next year' },
};

// Other languages' words: [singular, plural] per unit, the phrases, the
// auto words for -2 .. 2, and whether 0 takes the singular (French).
const REL = {
  fr: {
    units: { second: ['seconde', 'secondes'], minute: ['minute', 'minutes'], hour: ['heure', 'heures'], day: ['jour', 'jours'], week: ['semaine', 'semaines'], month: ['mois', 'mois'], quarter: ['trimestre', 'trimestres'], year: ['an', 'ans'] },
    past: (t) => `il y a ${t}`, future: (t) => `dans ${t}`, zero_singular: true,
    auto: { second: { 0: 'maintenant' }, minute: { 0: 'cette minute-ci' }, hour: { 0: 'cette heure-ci' },
      day: { '-2': 'avant-hier', '-1': 'hier', 0: 'aujourd’hui', 1: 'demain', 2: 'après-demain' },
      week: { '-1': 'la semaine dernière', 0: 'cette semaine', 1: 'la semaine prochaine' },
      month: { '-1': 'le mois dernier', 0: 'ce mois-ci', 1: 'le mois prochain' },
      quarter: { '-1': 'le trimestre dernier', 0: 'ce trimestre', 1: 'le trimestre prochain' },
      year: { '-1': 'l’année dernière', 0: 'cette année', 1: 'l’année prochaine' } },
  },
  de: {
    units: { second: ['Sekunde', 'Sekunden'], minute: ['Minute', 'Minuten'], hour: ['Stunde', 'Stunden'], day: ['Tag', 'Tagen'], week: ['Woche', 'Wochen'], month: ['Monat', 'Monaten'], quarter: ['Quartal', 'Quartalen'], year: ['Jahr', 'Jahren'] },
    past: (t) => `vor ${t}`, future: (t) => `in ${t}`, zero_singular: false,
    auto: { second: { 0: 'jetzt' }, minute: { 0: 'in dieser Minute' }, hour: { 0: 'in dieser Stunde' },
      day: { '-2': 'vorgestern', '-1': 'gestern', 0: 'heute', 1: 'morgen', 2: 'übermorgen' },
      week: { '-1': 'letzte Woche', 0: 'diese Woche', 1: 'nächste Woche' },
      month: { '-1': 'letzten Monat', 0: 'diesen Monat', 1: 'nächsten Monat' },
      quarter: { '-1': 'letztes Quartal', 0: 'dieses Quartal', 1: 'nächstes Quartal' },
      year: { '-1': 'letztes Jahr', 0: 'dieses Jahr', 1: 'nächstes Jahr' } },
  },
  es: {
    units: { second: ['segundo', 'segundos'], minute: ['minuto', 'minutos'], hour: ['hora', 'horas'], day: ['día', 'días'], week: ['semana', 'semanas'], month: ['mes', 'meses'], quarter: ['trimestre', 'trimestres'], year: ['año', 'años'] },
    past: (t) => `hace ${t}`, future: (t) => `dentro de ${t}`, zero_singular: false,
    auto: { second: { 0: 'ahora' }, minute: { 0: 'este minuto' }, hour: { 0: 'esta hora' },
      day: { '-2': 'anteayer', '-1': 'ayer', 0: 'hoy', 1: 'mañana', 2: 'pasado mañana' },
      week: { '-1': 'la semana pasada', 0: 'esta semana', 1: 'la próxima semana' },
      month: { '-1': 'el mes pasado', 0: 'este mes', 1: 'el próximo mes' },
      quarter: { '-1': 'el trimestre pasado', 0: 'este trimestre', 1: 'el próximo trimestre' },
      year: { '-1': 'el año pasado', 0: 'este año', 1: 'el próximo año' } },
  },
};

class RelativeTimeFormat {
  #locale;
  #numeric;
  #style;
  constructor(locales, options = {}) {
    this.#locale = resolve_locale(locales).locale;
    this.#numeric = options.numeric ?? 'always';
    if (!['always', 'auto'].includes(this.#numeric)) throw new RangeError(`Value ${this.#numeric} out of range for Intl.RelativeTimeFormat options property numeric`);
    this.#style = options.style ?? 'long';
  }
  static supportedLocalesOf(l) { return canonical_list(l); }
  resolvedOptions() { return { locale: this.#locale, style: this.#style, numeric: this.#numeric, numberingSystem: 'latn' }; }
  format(value, unit) {
    const n = Number(value);
    if (!Number.isFinite(n)) throw new RangeError('Invalid value: ' + String(value));
    let u = String(unit);
    if (u.endsWith('s')) u = u.slice(0, -1);
    if (!UNITS.includes(u)) throw new RangeError(`Invalid unit argument for format() '${unit}'`);
    const lang = REL[this.#locale.split('-')[0]];
    if (lang) {
      if (this.#numeric === 'auto' && !Object.is(n, -0) && lang.auto[u][n] !== undefined) return lang.auto[u][n];
      const a = Math.abs(n);
      const one = a === 1 || (a === 0 && lang.zero_singular);
      const text = `${a} ${lang.units[u][one ? 0 : 1]}`;
      return n < 0 || Object.is(n, -0) ? lang.past(text) : lang.future(text);
    }
    if (this.#numeric === 'auto' && !Object.is(n, -0) && AUTO[u][n] !== undefined) return AUTO[u][n];
    const a = Math.abs(n);
    const word = a === 1 ? u : u + 's';
    const text = `${group(String(a))} ${word}`;
    return n < 0 || Object.is(n, -0) ? `${text} ago` : `in ${text}`;
  }
  get [Symbol.toStringTag]() { return 'Intl.RelativeTimeFormat'; }
}

// ------------------------------------------------------------ numbers
function group(digits) {
  const [int, frac] = digits.split('.');
  const neg = int.startsWith('-');
  const d = neg ? int.slice(1) : int;
  let out = '';
  for (let i = 0; i < d.length; i++) {
    if (i > 0 && (d.length - i) % 3 === 0) out += ',';
    out += d[i];
  }
  return (neg ? '-' : '') + out + (frac !== undefined ? '.' + frac : '');
}

class NumberFormat {
  #o;
  constructor(locales, options = {}) {
    const { locale } = resolve_locale(locales);
    const style = options.style ?? 'decimal';
    const min = options.minimumFractionDigits ?? (style === 'currency' ? 2 : 0);
    const max = options.maximumFractionDigits ?? Math.max(min, style === 'currency' ? 2 : style === 'percent' ? 0 : 3);
    if (max < min || max > 100) throw new RangeError('maximumFractionDigits value is out of range.');
    this.#o = { locale, style, min, max, grouping: options.useGrouping ?? true, currency: options.currency };
  }
  static supportedLocalesOf(l) { return canonical_list(l); }
  resolvedOptions() { return { locale: this.#o.locale, numberingSystem: 'latn', style: this.#o.style, minimumFractionDigits: this.#o.min, maximumFractionDigits: this.#o.max }; }
  get format() {
    return (x) => {
      const o = this.#o;
      if (typeof x === 'bigint') return o.grouping ? group(String(x)) : String(x);
      let n = Number(x);
      if (Number.isNaN(n)) return 'NaN';
      if (!Number.isFinite(n)) return n < 0 ? '-∞' : '∞';
      if (o.style === 'percent') n *= 100;
      let s = Math.abs(n).toFixed(o.max);
      if (o.max > o.min) s = s.replace(new RegExp(`\\.?0{1,${o.max - o.min}}$`), '');
      if (s.includes('.') === false && o.min > 0) s += '.' + '0'.repeat(o.min);
      const neg = n < 0 && Number(s) !== 0;
      let out = o.grouping ? group(s) : s;
      if (o.style === 'percent') out += '%';
      if (o.style === 'currency') out = ({ USD: '$', GBP: '£', EUR: '€', JPY: '¥' }[o.currency] ?? o.currency + ' ') + out;
      return (neg ? '-' : '') + out;
    };
  }
  formatToParts(x) { return [{ type: 'literal', value: this.format(x) }]; }
  get [Symbol.toStringTag]() { return 'Intl.NumberFormat'; }
}

class PluralRules {
  #type;
  constructor(locales, options = {}) { resolve_locale(locales); this.#type = options.type ?? 'cardinal'; }
  static supportedLocalesOf(l) { return canonical_list(l); }
  select(n) {
    n = Number(n);
    if (this.#type === 'ordinal') {
      const a = n % 10, b = n % 100;
      if (a === 1 && b !== 11) return 'one';
      if (a === 2 && b !== 12) return 'two';
      if (a === 3 && b !== 13) return 'few';
      return 'other';
    }
    return n === 1 ? 'one' : 'other';
  }
  get [Symbol.toStringTag]() { return 'Intl.PluralRules'; }
}

class Collator {
  #numeric;
  constructor(locales, options = {}) { resolve_locale(locales); this.#numeric = Boolean(options.numeric); }
  get compare() {
    return (a, b) => {
      a = String(a); b = String(b);
      if (this.#numeric) {
        const na = Number(a), nb = Number(b);
        if (!Number.isNaN(na) && !Number.isNaN(nb)) return na < nb ? -1 : na > nb ? 1 : 0;
      }
      return a.localeCompare(b);
    };
  }
}

const Intl = {
  getCanonicalLocales: (l) => canonical_list(l),
  DateTimeFormat, RelativeTimeFormat, NumberFormat, PluralRules, Collator,
  supportedValuesOf: (k) => (k === 'timeZone' ? ['UTC'] : []),
};
Object.defineProperty(Intl, Symbol.toStringTag, { value: 'Intl', configurable: true });
Object.defineProperty(g, 'Intl', { value: Intl, writable: true, configurable: true, enumerable: false });

// Date's locale methods with arguments go through Intl, as ECMA-402 says.
const date_proto = Date.prototype;
const plain = { toLocaleString: date_proto.toLocaleString, toLocaleDateString: date_proto.toLocaleDateString, toLocaleTimeString: date_proto.toLocaleTimeString };
const wrap = (name, defaults) => function (locales, options) {
  if (locales === undefined && options === undefined) return plain[name].call(this);
  const t = date_proto.getTime.call(this);
  if (Number.isNaN(t)) return 'Invalid Date';
  const o = { ...(options ?? {}) };
  if (!FIELDS.some((k) => o[k] !== undefined) && !o.dateStyle && !o.timeStyle) Object.assign(o, defaults);
  return new DateTimeFormat(locales, o).format(t);
};
const ALL = { year: 'numeric', month: 'numeric', day: 'numeric', hour: 'numeric', minute: '2-digit', second: '2-digit' };
for (const [name, d] of [['toLocaleString', ALL], ['toLocaleDateString', { year: 'numeric', month: 'numeric', day: 'numeric' }], ['toLocaleTimeString', { hour: 'numeric', minute: '2-digit', second: '2-digit' }]]) {
  Object.defineProperty(date_proto, name, { value: wrap(name, d), writable: true, configurable: true, enumerable: false });
}

// Number's and BigInt's locale strings, likewise.
Object.defineProperty(Number.prototype, 'toLocaleString', {
  value: function toLocaleString(locales, options) { return new NumberFormat(locales, options).format(Number.prototype.valueOf.call(this)); },
  writable: true, configurable: true, enumerable: false,
});
