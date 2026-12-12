/**
 * Jarvis ⇄ Mashov: absences (חיסורים) and justification requests, from Telegram.
 *
 * Add this file to the Jarvis Apps Script project (Files → + → Script, name it "mashov"), then hook it in twice:
 *
 *  1. In the code that handles the HUD/bridge APIs (where "home_poll" is handled), AFTER the token is checked:
 *         const m = mashovApi_(req);           // req = the parsed JSON body: {api, token, ...}
 *         if (m !== undefined) return <reply ok with m>;   // the same way the other APIs answer {ok:true, data:m}
 *
 *  2. At the very start of the Telegram update handler (before the message goes to the AI brain):
 *         if (mashovOnTelegram_(update)) return;
 *
 * Telegram: the bot token is read from the script property MASHOV_TG_TOKEN, or TELEGRAM_TOKEN / TELEGRAM_BOT_TOKEN /
 * BOT_TOKEN / TG_TOKEN, whichever exists. The chat is the one you last wrote "/משוב" or "יצאתי..." from.
 *
 * What you can write to Jarvis:
 *   יצאתי ב-12:30            (today)       יצאתי אתמול ב-11:15 כי היה לי רופא
 *   יצאתי 10.12 בשעה 13:00               לא הגעתי היום   /   נעדרתי אתמול בגלל מחלה
 *   /משוב                     status + look in Mashov now
 *   /משוב הכל                 ask again about every absence that isn't justified
 *   /משוב סיבה                list the school's reasons;   /משוב סיבה 3  or  /משוב סיבה מחלה  sets the default
 *   /משוב הערה <טקסט>         default remark for requests
 *   /משוב אוטומטי כן|לא       כן = absences after a time you reported are justified without asking (with the default reason)
 *   /משוב יציאות              the exits you reported;   /משוב מחק יציאה 10.12  deletes one
 */

const MASHOV_TZ = 'Asia/Jerusalem';
const MASHOV_MARGIN_MIN = 10;   // a lesson that starts up to 10 minutes before the time you left still counts
const MASHOV_KEEP_DAYS = 45;

/* ------------------------------------------------------------------ storage */

function mGet_(name, fallback) {
  const v = PropertiesService.getScriptProperties().getProperty('MASHOV_' + name);
  if (v == null) return fallback;
  try { return JSON.parse(v); } catch (e) { return fallback; }
}
function mSet_(name, value) {
  PropertiesService.getScriptProperties().setProperty('MASHOV_' + name, JSON.stringify(value));
}
function mLocked_(fn) {
  const lock = LockService.getScriptLock();
  lock.waitLock(20000);
  try { return fn(); } finally { lock.releaseLock(); }
}

/* ------------------------------------------------------------------ dates */

function mDay_(offset) {
  return Utilities.formatDate(new Date(Date.now() + (offset || 0) * 86400000), MASHOV_TZ, 'yyyy-MM-dd');
}
function mPretty_(iso) {
  const p = String(iso).split('-');
  const wd = 'אבגדהוש'[new Date(Date.UTC(+p[0], +p[1] - 1, +p[2])).getUTCDay()];
  return 'יום ' + wd + "' " + (+p[2]) + '.' + (+p[1]);
}
function mMinutes_(hhmm) {
  const m = /^(\d{1,2}):(\d{2})/.exec(hhmm || '');
  return m ? +m[1] * 60 + +m[2] : null;
}
function mEsc_(s) {
  return String(s == null ? '' : s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
}

/** Read "יצאתי אתמול ב-12:30 כי..." → {date, time, reason}, or null when the text isn't about leaving school. */
function mParseExit_(text) {
  const t = ' ' + String(text || '').trim() + ' ';
  const wholeDay = /(לא הגעתי|לא הייתי|נעדרתי|חסרתי)/.test(t);
  const left = /(יצאתי|עזבתי|הלכתי הביתה|השתחררתי|שוחררתי)/.test(t);
  if (!wholeDay && !left) return null;

  let rest = t, time = null, m;
  if ((m = /(\d{1,2}):(\d{2})/.exec(rest))) {
    time = m; rest = rest.replace(m[0], ' ');
  } else if ((m = /(?:בשעה|ב-|ב־|\sב)\s*(\d{1,2})(?:\.(\d{2}))?(?=[\s,.!?]|$)/.exec(rest)) && +m[1] >= 7 && +m[1] <= 18) {
    time = m; rest = rest.replace(m[0], ' ');
  }
  if (left && !time) return null;   // "יצאתי לרוץ" – not about school

  let date = mDay_(0);
  if (/שלשום/.test(rest)) date = mDay_(-2);
  else if (/אתמול/.test(rest)) date = mDay_(-1);
  else if ((m = /(\d{1,2})[./](\d{1,2})(?:[./](\d{2,4}))?/.exec(rest))) {
    const now = mDay_(0).split('-');
    let y = m[3] ? +m[3] : +now[0];
    if (y < 100) y += 2000;
    if (!m[3] && (+m[2] > +now[1] || (+m[2] === +now[1] && +m[1] > +now[2]))) y -= 1;   // "28.12" in January
    date = y + '-' + ('0' + m[2]).slice(-2) + '-' + ('0' + m[1]).slice(-2);
  } else {
    const days = ['ראשון', 'שני', 'שלישי', 'רביעי', 'חמישי', 'שישי'];
    for (let i = 0; i < days.length; i++) {
      if (new RegExp('יום\\s*' + days[i]).test(rest)) {
        for (let back = 0; back < 7; back++) {
          const d = mDay_(-back), p = d.split('-');
          if (new Date(Date.UTC(+p[0], +p[1] - 1, +p[2])).getUTCDay() === i) { date = d; break; }
        }
      }
    }
  }
  const why = /(?:כי|בגלל|סיבה[:\s])\s*(.+)$/.exec(t.trim());
  return {
    date: date,
    time: time ? ('0' + time[1]).slice(-2) + ':' + (time[2] || '00') : '00:00',
    reason: why ? why[1].trim().slice(0, 200) : '',
  };
}

/** Does an absence fall after the time you reported leaving that day? */
function mCovered_(abs, exit) {
  if (!exit || exit.date !== abs.date) return false;
  if (exit.time === '00:00') return true;
  const start = mMinutes_(abs.start);
  return start != null && start >= mMinutes_(exit.time) - MASHOV_MARGIN_MIN;
}

/* ------------------------------------------------------------------ Telegram */

function mTgToken_() {
  const p = PropertiesService.getScriptProperties();
  const names = ['MASHOV_TG_TOKEN', 'TELEGRAM_TOKEN', 'TELEGRAM_BOT_TOKEN', 'BOT_TOKEN', 'TG_TOKEN'];
  for (let i = 0; i < names.length; i++) { const v = p.getProperty(names[i]); if (v) return v; }
  throw new Error('No Telegram token: add the script property MASHOV_TG_TOKEN');
}
function mTg_(method, payload) {
  const r = UrlFetchApp.fetch('https://api.telegram.org/bot' + mTgToken_() + '/' + method, {
    method: 'post', contentType: 'application/json', payload: JSON.stringify(payload), muteHttpExceptions: true,
  });
  const out = JSON.parse(r.getContentText() || '{}');
  return out.ok ? out.result : null;
}
function mSay_(text, keyboard) {
  const chat = mGet_('CHAT', null);
  if (!chat) return null;
  const msg = { chat_id: chat, text: text, parse_mode: 'HTML', disable_web_page_preview: true };
  if (keyboard) msg.reply_markup = { inline_keyboard: keyboard };
  return mTg_('sendMessage', msg);
}
function mEdit_(group, text, keyboard) {
  if (!group.chat || !group.msg) return mSay_(text, keyboard);
  return mTg_('editMessageText', {
    chat_id: group.chat, message_id: group.msg, text: text, parse_mode: 'HTML',
    reply_markup: { inline_keyboard: keyboard || [] },
  });
}

/* ------------------------------------------------------------------ groups: one question per day */

function mReasonName_(id) {
  const r = mGet_('REASONS', []).filter(function (x) { return x.id === id; })[0];
  return r ? r.name : (id != null ? 'סיבה ' + id : '');
}

function mGroupText_(g) {
  const absMap = mGet_('ABS', {});
  const lines = g.keys.map(function (k) {
    const a = g.items[k] || absMap[k] || {};
    return '• שיעור ' + a.lesson + (a.start ? ' (' + a.start + ')' : '') + (a.subject ? ' – ' + mEsc_(a.subject) : '') +
      (a.type && a.type.indexOf('חיסור') < 0 ? ' [' + mEsc_(a.type) + ']' : '');
  });
  let s = '📋 <b>חיסורים במשוב – ' + mPretty_(g.date) + '</b>\n' + lines.join('\n');
  if (g.exit) s += '\n🚪 רשום אצלי: ' + (g.exit.time === '00:00' ? 'לא הגעת באותו יום' : 'יצאת ב-' + g.exit.time) +
    (g.exit.reason ? ' (' + mEsc_(g.exit.reason) + ')' : '');
  return s;
}

function mAskKeyboard_(gid) {
  const rules = mGet_('RULES', {});
  const rows = [];
  if (rules.reasonId != null) rows.push([{ text: '✅ הצדק – ' + mReasonName_(rules.reasonId), callback_data: 'm|j|' + gid + '|d' }]);
  rows.push([{ text: '📝 בחר סיבה', callback_data: 'm|r|' + gid }, { text: '❌ לא להצדיק', callback_data: 'm|x|' + gid }]);
  return rows;
}

function mReasonsKeyboard_(gid) {
  const reasons = mGet_('REASONS', []);
  const rows = [];
  for (let i = 0; i < reasons.length && i < 24; i += 2) {
    const row = [{ text: reasons[i].name.slice(0, 30), callback_data: 'm|j|' + gid + '|' + i }];
    if (reasons[i + 1]) row.push({ text: reasons[i + 1].name.slice(0, 30), callback_data: 'm|j|' + gid + '|' + (i + 1) });
    rows.push(row);
  }
  rows.push([{ text: '↩️ חזרה', callback_data: 'm|b|' + gid }]);
  return rows;
}

function mNewGroup_(date, absList, exit) {
  const groups = mGet_('GROUPS', {});
  const gid = String(Date.now() % 1e9) + Math.floor(Math.random() * 100);
  const items = {};
  absList.forEach(function (a) { items[a.key] = a; });
  groups[gid] = { date: date, keys: absList.map(function (a) { return a.key; }), items: items, exit: exit || null,
                  state: 'ask', made: Date.now() };
  mSet_('GROUPS', mTrimGroups_(groups));
  return gid;
}

function mTrimGroups_(groups) {
  const cutoff = Date.now() - MASHOV_KEEP_DAYS * 86400000;
  Object.keys(groups).forEach(function (k) { if (groups[k].made < cutoff) delete groups[k]; });
  return groups;
}

/** Queue a justification for a group; Mashov gets it the next time the phone bridge polls (within ~20 seconds). */
function mQueueJustify_(gid, reasonId, how) {
  const groups = mGet_('GROUPS', {});
  const g = groups[gid];
  if (!g) return null;
  const rules = mGet_('RULES', {});
  const remark = (g.exit && g.exit.reason) || rules.remark || '';
  const id = 'j' + Date.now() + Math.floor(Math.random() * 1000);
  const queue = mGet_('QUEUE', []);
  queue.push({ id: id, action: 'justify', date: g.date, reason_id: reasonId, remark: remark, gid: gid,
               lessons: g.keys.map(function (k) { return (g.items[k] || {}).lesson; }).filter(function (n) { return n; }) });
  mSet_('QUEUE', queue);
  const inflight = mGet_('INFLIGHT', {});
  inflight[id] = gid;
  mSet_('INFLIGHT', mTrimInflight_(inflight));
  g.state = 'sending'; g.reasonId = reasonId; g.how = how;
  mSet_('GROUPS', groups);
  return g;
}

function mAskOrAuto_(date, list, exit) {
  if (!list.length) return;
  const rules = mGet_('RULES', {});
  const gid = mNewGroup_(date, list, exit);
  const g = mGet_('GROUPS', {})[gid];
  if (exit && rules.auto && rules.reasonId != null) {
    mQueueJustify_(gid, rules.reasonId, 'auto');
    const sent = mSay_(mGroupText_(g) + '\n⏳ מצדיק אוטומטית (' + mEsc_(mReasonName_(rules.reasonId)) + ')…');
    mRemember_(gid, sent);
  } else {
    const sent = mSay_(mGroupText_(g) + '\n\nלהצדיק?', mAskKeyboard_(gid));
    mRemember_(gid, sent);
  }
}

function mRemember_(gid, sent) {
  if (!sent) return;
  const groups = mGet_('GROUPS', {});
  if (groups[gid]) { groups[gid].chat = sent.chat.id; groups[gid].msg = sent.message_id; mSet_('GROUPS', groups); }
}

/** Ask about absences nobody asked about yet, one message per day (split by the time you left, if you told me). */
function mAskNew_(onlyDate) {
  const absMap = mGet_('ABS', {});
  const asked = mGet_('ASKED', {});
  const exits = mGet_('EXITS', {});
  const byDate = {};
  Object.keys(absMap).forEach(function (k) {
    const a = absMap[k];
    if (asked[k] || (onlyDate && a.date !== onlyDate)) return;
    (byDate[a.date] = byDate[a.date] || []).push(a);
  });
  Object.keys(byDate).sort().forEach(function (date) {
    const list = byDate[date].sort(function (a, b) { return a.lesson - b.lesson; });
    const exit = exits[date];
    const after = list.filter(function (a) { return mCovered_(a, exit); });
    const before = list.filter(function (a) { return !mCovered_(a, exit); });
    mAskOrAuto_(date, after, exit);
    mAskOrAuto_(date, before, null);
    list.forEach(function (a) { asked[a.key] = 1; });
  });
  mSet_('ASKED', asked);
}

/* ------------------------------------------------------------------ APIs for the phone bridge */

function mashovApi_(req) {
  const api = String((req && req.api) || '');
  if (api.indexOf('mashov_') !== 0) return undefined;
  return mLocked_(function () {
    if (api === 'mashov_report') {
      const absMap = {};
      (req.absences || []).forEach(function (a) { absMap[a.key] = a; });
      mSet_('ABS', absMap);
      if (req.reasons && req.reasons.length) mSet_('REASONS', req.reasons);
      // forget questions about absences that are justified now (so they're asked again if they come back)
      const asked = mGet_('ASKED', {});
      Object.keys(asked).forEach(function (k) { if (!absMap[k]) delete asked[k]; });
      mSet_('ASKED', asked);
      mSet_('SEEN', { at: Date.now(), count: Object.keys(absMap).length, dry: !!req.dry_run });
      mAskNew_();
      return { asked: true };
    }
    if (api === 'mashov_poll') {
      const queue = mGet_('QUEUE', []);
      mSet_('QUEUE', []);
      return queue;
    }
    if (api === 'mashov_result') {
      const groups = mGet_('GROUPS', {});
      const r = req.result || {};
      const gid = mGet_('INFLIGHT', {})[req.id];
      const g = groups[gid];
      if (g) {
        g.state = r.ok ? 'sent' : 'failed';
        mSet_('GROUPS', groups);
        const head = mGroupText_(g);
        if (r.ok) mEdit_(g, head + '\n' + (r.dry_run ? '🧪 מצב ניסיון: לא נשלח באמת למשוב' :
          '✅ נשלחה בקשת הצדקה (' + mEsc_(mReasonName_(g.reasonId)) + '). ממתינה לאישור בית הספר.'));
        else mEdit_(g, head + '\n⚠️ המשוב לא קיבל את הבקשה: ' + mEsc_(r.error || 'שגיאה'), mAskKeyboard_(gid));
      }
      return { done: true };
    }
    if (api === 'mashov_status') {   // for the HUD, if you want to show it there
      return { seen: mGet_('SEEN', null), absences: mGet_('ABS', {}), exits: mGet_('EXITS', {}), rules: mGet_('RULES', {}) };
    }
    throw new Error('Unknown api ' + api);
  });
}

/* ------------------------------------------------------------------ Telegram updates */

function mashovOnTelegram_(update) {
  try {
    if (update.callback_query && /^m\|/.test(update.callback_query.data || '')) {
      mLocked_(function () { mOnButton_(update.callback_query); });
      return true;
    }
    const msg = update.message;
    if (!msg || !msg.text) return false;
    const text = msg.text.trim();
    if (/^\/?(משוב|mashov)(\s|$)/i.test(text)) {
      mLocked_(function () { mSet_('CHAT', msg.chat.id); mOnCommand_(text.replace(/^\/?(משוב|mashov)\s*/i, '')); });
      return true;
    }
    const exit = mParseExit_(text);
    if (exit) {
      mLocked_(function () { mSet_('CHAT', msg.chat.id); mOnExit_(exit); });
      return true;
    }
  } catch (e) {
    try { mSay_('⚠️ משוב: ' + mEsc_(e.message)); } catch (ignored) {}
    return true;
  }
  return false;
}

function mOnExit_(exit) {
  const exits = mGet_('EXITS', {});
  exits[exit.date] = exit;
  const cutoff = mDay_(-MASHOV_KEEP_DAYS);
  Object.keys(exits).forEach(function (d) { if (d < cutoff) delete exits[d]; });
  mSet_('EXITS', exits);
  const rules = mGet_('RULES', {});
  let reply = '🚪 רשמתי: ' + mPretty_(exit.date) + ' – ' +
    (exit.time === '00:00' ? 'לא הגעת לבית הספר' : 'יצאת ב-' + exit.time) + (exit.reason ? ' (' + mEsc_(exit.reason) + ')' : '') + '.\n';
  reply += rules.auto && rules.reasonId != null
    ? 'חיסורים אחרי השעה הזו אצדיק אוטומטית עם הסיבה "' + mEsc_(mReasonName_(rules.reasonId)) + '".'
    : 'כשיופיעו חיסורים במשוב אחרי השעה הזו, אשאל אותך אם להצדיק.';
  mSay_(reply);
  // absences of that day that are already known and still waiting for an answer: ask again with the new info
  const absMap = mGet_('ABS', {});
  const asked = mGet_('ASKED', {});
  const groups = mGet_('GROUPS', {});
  const answered = {};
  Object.keys(groups).forEach(function (gid) {
    const g = groups[gid];
    if (g.state !== 'ask') g.keys.forEach(function (k) { answered[k] = 1; });
    else if (g.date === exit.date) {   // the old question is replaced by one that knows when you left
      g.state = 'old';
      mEdit_(g, mGroupText_(g) + '\n↪️ עודכן – ראה את ההודעה החדשה.');
    }
  });
  mSet_('GROUPS', groups);
  Object.keys(absMap).forEach(function (k) {
    if (absMap[k].date === exit.date && !answered[k]) delete asked[k];
  });
  mSet_('ASKED', asked);
  mAskNew_(exit.date);
  mQueueScan_();
}

function mQueueScan_() {
  const queue = mGet_('QUEUE', []);
  if (!queue.some(function (c) { return c.action === 'scan'; })) queue.push({ id: 's' + Date.now(), action: 'scan' });
  mSet_('QUEUE', queue);
}

function mOnCommand_(arg) {
  const rules = mGet_('RULES', {});
  const reasons = mGet_('REASONS', []);
  let m;
  if (!arg) {
    const seen = mGet_('SEEN', null);
    const absMap = mGet_('ABS', {});
    const keys = Object.keys(absMap).sort();
    let s = '🏫 <b>משוב</b>\n';
    s += seen ? 'בדיקה אחרונה: ' + Utilities.formatDate(new Date(seen.at), MASHOV_TZ, 'dd.MM HH:mm') +
      (seen.dry ? ' (מצב ניסיון)' : '') + '\n' : 'הגשר בטלפון עוד לא דיווח. בדוק ש-mashov.py רץ.\n';
    s += 'חיסורים לא מוצדקים: ' + keys.length + '\n';
    keys.slice(0, 15).forEach(function (k) {
      const a = absMap[k];
      s += '• ' + mPretty_(a.date) + ' שיעור ' + a.lesson + (a.subject ? ' – ' + mEsc_(a.subject) : '') + '\n';
    });
    s += '\nסיבת ברירת מחדל: ' + (rules.reasonId != null ? mEsc_(mReasonName_(rules.reasonId)) : 'לא נקבעה (/משוב סיבה)');
    s += '\nהצדקה אוטומטית: ' + (rules.auto ? 'כן' : 'לא');
    s += '\n\nבודק עכשיו במשוב…';
    mSay_(s);
    mQueueScan_();
    return;
  }
  if (/^(הכל|הכול|שאל)$/.test(arg)) {
    mSet_('ASKED', {});
    mAskNew_();
    return;
  }
  if ((m = /^סיבה\s*(.*)$/.exec(arg))) {
    const want = m[1].trim();
    if (!want) {
      mSay_(reasons.length
        ? 'סיבות ההצדקה של בית הספר:\n' + reasons.map(function (r, i) { return (i + 1) + '. ' + mEsc_(r.name); }).join('\n') +
          '\n\nלבחירה: /משוב סיבה <מספר או שם>'
        : 'עוד לא קיבלתי מהמשוב את רשימת הסיבות. נסה שוב אחרי שהגשר בטלפון ידווח.');
      return;
    }
    const byNum = /^\d+$/.test(want) ? reasons[+want - 1] : null;
    const byName = reasons.filter(function (r) { return r.name.indexOf(want) >= 0; })[0];
    const pick = byNum || byName;
    if (!pick) { mSay_('לא מצאתי סיבה כזו. /משוב סיבה מציג את הרשימה.'); return; }
    rules.reasonId = pick.id;
    mSet_('RULES', rules);
    mSay_('✔️ סיבת ברירת המחדל: ' + mEsc_(pick.name));
    return;
  }
  if ((m = /^הערה\s*(.*)$/.exec(arg))) {
    rules.remark = m[1].trim().slice(0, 200);
    mSet_('RULES', rules);
    mSay_(rules.remark ? '✔️ הערה לבקשות: ' + mEsc_(rules.remark) : '✔️ בלי הערה.');
    return;
  }
  if ((m = /^אוטומטי\s*(.*)$/.exec(arg))) {
    rules.auto = /^(כן|on|1|true|הפעל)/i.test(m[1].trim());
    mSet_('RULES', rules);
    mSay_(rules.auto
      ? (rules.reasonId != null
        ? '✔️ מעכשיו: חיסורים אחרי שעה שדיווחת שיצאת – אצדיק לבד עם "' + mEsc_(mReasonName_(rules.reasonId)) + '". על כל השאר אשאל.'
        : '✔️ הופעל, אבל צריך לבחור קודם סיבת ברירת מחדל: /משוב סיבה')
      : '✔️ כבוי: אשאל אותך על כל חיסור לפני שאני מצדיק.');
    return;
  }
  if (/^יציאות$/.test(arg)) {
    const exits = mGet_('EXITS', {});
    const days = Object.keys(exits).sort().reverse().slice(0, 15);
    mSay_(days.length ? '🚪 יציאות שדיווחת:\n' + days.map(function (d) {
      const e = exits[d];
      return '• ' + mPretty_(d) + ' – ' + (e.time === '00:00' ? 'כל היום' : e.time) + (e.reason ? ' (' + mEsc_(e.reason) + ')' : '');
    }).join('\n') : 'לא דיווחת על יציאות.');
    return;
  }
  if ((m = /^מחק יציאה\s*(.*)$/.exec(arg))) {
    const parsed = mParseExit_('לא הגעתי ' + m[1]);
    const exits = mGet_('EXITS', {});
    if (parsed && exits[parsed.date]) { delete exits[parsed.date]; mSet_('EXITS', exits); mSay_('✔️ נמחק.'); }
    else mSay_('לא מצאתי יציאה בתאריך הזה.');
    return;
  }
  mSay_('פקודות משוב:\n/משוב – מצב ובדיקה עכשיו\n/משוב הכל – לשאול שוב על כל החיסורים\n/משוב סיבה [מספר/שם]\n' +
    '/משוב הערה <טקסט>\n/משוב אוטומטי כן/לא\n/משוב יציאות\n/משוב מחק יציאה 10.12\n\n' +
    'ולדווח: "יצאתי ב-12:30", "יצאתי אתמול ב-11:00 כי היה לי רופא", "לא הגעתי היום".');
}

function mOnButton_(cq) {
  const parts = cq.data.split('|');   // m|<action>|<gid>|<reason index or d>
  const action = parts[1], gid = parts[2];
  const groups = mGet_('GROUPS', {});
  const g = groups[gid];
  g && (g.chat = cq.message.chat.id, g.msg = cq.message.message_id, mSet_('GROUPS', groups));
  mSet_('CHAT', cq.message.chat.id);
  if (!g) { mTg_('answerCallbackQuery', { callback_query_id: cq.id, text: 'השאלה הזו כבר לא בתוקף' }); return; }
  if (g.state !== 'ask' && g.state !== 'failed' && action !== 'b') {
    mTg_('answerCallbackQuery', { callback_query_id: cq.id, text: 'כבר טופל' });
    return;
  }
  if (action === 'r') {
    const reasons = mGet_('REASONS', []);
    mTg_('answerCallbackQuery', { callback_query_id: cq.id });
    if (!reasons.length) { mSay_('עוד לא קיבלתי מהמשוב את רשימת הסיבות.'); return; }
    mEdit_(g, mGroupText_(g) + '\n\nבאיזו סיבה?', mReasonsKeyboard_(gid));
    return;
  }
  if (action === 'b') {
    mTg_('answerCallbackQuery', { callback_query_id: cq.id });
    mEdit_(g, mGroupText_(g) + '\n\nלהצדיק?', mAskKeyboard_(gid));
    return;
  }
  if (action === 'x') {
    g.state = 'skip';
    mSet_('GROUPS', groups);
    mTg_('answerCallbackQuery', { callback_query_id: cq.id, text: 'בסדר, לא מצדיק' });
    mEdit_(g, mGroupText_(g) + '\n➖ לא להצדיק.');
    return;
  }
  if (action === 'j') {
    const rules = mGet_('RULES', {});
    const reasons = mGet_('REASONS', []);
    const reasonId = parts[3] === 'd' ? rules.reasonId : (reasons[+parts[3]] || {}).id;
    if (reasonId == null) { mTg_('answerCallbackQuery', { callback_query_id: cq.id, text: 'לא נבחרה סיבה' }); return; }
    mQueueJustify_(gid, reasonId, 'button');
    mTg_('answerCallbackQuery', { callback_query_id: cq.id, text: 'שולח למשוב…' });
    mEdit_(mGet_('GROUPS', {})[gid], mGroupText_(g) + '\n⏳ שולח בקשת הצדקה (' + mEsc_(mReasonName_(reasonId)) + ')…');
  }
}

function mTrimInflight_(inflight) {
  const keys = Object.keys(inflight);
  keys.slice(0, Math.max(0, keys.length - 100)).forEach(function (k) { delete inflight[k]; });
  return inflight;
}
