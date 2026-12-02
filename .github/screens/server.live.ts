import fs from 'node:fs';
import * as openpgp from 'openpgp';
import http from 'node:http';
import { harness } from '../../tests/harness';
import { ingest } from '../../src/server/mail/ingest';
import { buildMime } from '../../src/server/mail/compose';
import { all, get, run } from '../../src/server/db/index';
import { config } from '../../src/server/config';

// Wren with sample mail on http://127.0.0.1:8787, for the Mac app's screenshot run. Copied into a checkout of
// genisis-lab/mail by .github/workflows/screenshots.yml; it writes the app password to .github/screens/creds.json.

const day = 86_400_000;
const at = (daysAgo: number, hour: number) => { const d = new Date(Date.now() - daysAgo * day); d.setHours(hour, 15, 0, 0); return d; };

it('serves Wren with sample mail', async () => {
  const h = harness();
  await h.setup();
  await h.login('admin@wren.test', 'a very long password', 'admin');
  await h.call('PUT', '/api/admin/settings', { 'jmap.enabled': true });
  const key = (await h.call('POST', '/api/account/api-keys', { name: 'Mac', scope: 'mail' })).body.key;
  const mail = async (m: any) => {
    const { raw } = await buildMime({ to: [{ address: 'admin@wren.test', name: 'Ada Admin' }], ...m });
    await ingest(raw, { rcptTo: ['admin@wren.test'], source: 'test' });
  };
  await mail({ from: { address: 'alan@example.org', name: 'Alan Turing' }, subject: 'Quarterly numbers', date: at(9, 10), text: 'Hi Ada,\n\nThe quarterly numbers are in. Revenue is up 12% and churn is down. Full sheet attached.\n\nAlan' , attachments: [{ filename: 'Q3 numbers.csv', contentType: 'text/csv', content: Buffer.from('month,revenue\nJul,120\nAug,128\nSep,134\n') }] });
  await mail({ from: { address: 'news@weeklybyte.example', name: 'The Weekly Byte' }, subject: 'This week: variable fonts, explained', date: at(3, 7), html: '<div style="max-width:560px;margin:auto;font-family:Georgia,serif"><img src="https://weeklybyte.example/hero.png" width="560" height="200" alt="Hero"><h1 style="font-size:26px">Variable fonts, explained</h1><p>One file, every weight. This week we look at how variable fonts work, why they load faster, and how to use optical sizing on the web.</p><p><a href="https://weeklybyte.example/read?utm_source=newsletter&id=42">Read the full issue →</a></p><img src="https://weeklybyte.example/open.gif?u=ada" width="1" height="1" alt=""></div>' });
  await mail({ from: { address: 'ada@lovelace.example', name: 'Ada Lovelace' }, subject: 'Notes on the Analytical Engine', date: at(2, 16), html: '<p>Dear Ada,</p><p>I have finished my notes on the engine. Note G has the algorithm for Bernoulli numbers; I would value your thoughts before I send it to Charles.</p><p>With warm regards,<br>Ada</p>', attachments: [{ filename: 'Note G.pdf', contentType: 'application/pdf', content: Buffer.from('%PDF-1.4 sample') }] });
  await mail({ from: { address: 'margaret@hamilton.example', name: 'Margaret Hamilton' }, subject: 'Launch checklist for Monday', date: at(1, 11), text: 'Here is the checklist for Monday. Please check items 4 and 7 before 9am.\n\n1. Freeze the release branch\n2. Run the full suite\n3. Tag the build\n4. Update the status page\n...' });
  await mail({ from: { address: 'grace@example.com', name: 'Grace Hopper' }, subject: 'Lunch on Friday?', date: at(0, 9), messageId: 'lunch-1@example.com', html: '<p>Hi Ada,</p><p>Are you free for lunch on Friday? There is a new place near the harbour that does excellent fish.</p><p>Grace</p>' });
  await mail({ from: { address: 'katherine@example.com', name: 'Katherine Johnson' }, cc: [{ address: 'grace@example.com', name: 'Grace Hopper' }], subject: 'Re: Lunch on Friday?', date: at(0, 10), inReplyTo: 'lunch-1@example.com', references: ['lunch-1@example.com'], html: '<p>Count me in! 12:30 works for me.</p><blockquote>Are you free for lunch on Friday? There is a new place near the harbour that does excellent fish.</blockquote><p>Katherine</p>' });
  // Mail for the newer screens: a quoted reply, a fixed-width newsletter, a link that names another site, a thread of several people, a draft.
  await mail({ from: { address: 'alan@example.org', name: 'Alan Turing' }, subject: 'Budget review', date: at(5, 9), messageId: 'budget-1@example.org', html: '<p>Ada, can you look over the draft budget before Friday?</p>' });
  await mail({ from: { address: 'grace@example.com', name: 'Grace Hopper' }, subject: 'Re: Budget review', date: at(5, 13), inReplyTo: 'budget-1@example.org', references: ['budget-1@example.org'], html: '<div dir="ltr"><p>Looks fine to me, with one change to the travel line.</p></div><br><div class="gmail_quote"><div dir="ltr" class="gmail_attr">On Mon, Alan Turing &lt;alan@example.org&gt; wrote:<br></div><blockquote class="gmail_quote" type="cite" style="margin:0 0 0 .8ex;border-left:1px solid #ccc;padding-left:1ex"><p>Ada, can you look over the draft budget before Friday?</p></blockquote></div>' });
  await mail({ from: { address: 'deals@fastmart.example', name: 'FastMart Deals' }, subject: 'Your spring catalogue', date: at(4, 8), html: '<html><body style="margin:0;background:#ffffff;color:#222"><table width="600" style="width:600px;background:#ffffff;margin:auto;font-family:Arial,sans-serif"><tr><td style="padding:24px;background:#f4f4f4"><h1 style="margin:0;color:#111">Spring catalogue</h1></td></tr><tr><td style="padding:24px"><p>Everything for the garden, up to 40% off this week only.</p><p><a href="https://fastmart.example/spring" style="background:#0a7;color:#fff;padding:10px 16px;text-decoration:none">Shop now</a></p></td></tr></table></body></html>' });
  await mail({ from: { address: 'billing@bank-alerts.example', name: 'Your Bank' }, subject: 'Confirm your statement', date: at(6, 15), html: '<p>Your statement is ready. Sign in at <a href="https://other.example/login">www.bank.example</a> to read it.</p>' });
  await mail({ from: { address: 'maria@example.net', name: 'Maria Lopez' }, cc: [{ address: 'grace@example.com', name: 'Grace Hopper' }, { address: 'alan@example.org', name: 'Alan Turing' }], subject: 'Offsite plans', date: at(7, 10), messageId: 'offsite-1@example.net', text: 'Team, a first plan for the offsite: two days, near the coast.\n\nMaria' });
  await mail({ from: { address: 'grace@example.com', name: 'Grace Hopper' }, cc: [{ address: 'maria@example.net', name: 'Maria Lopez' }], subject: 'Re: Offsite plans', date: at(7, 12), inReplyTo: 'offsite-1@example.net', references: ['offsite-1@example.net'], text: 'Coast works for me. Can we do Thursday and Friday?\n\nGrace' });
  await mail({ from: { address: 'alan@example.org', name: 'Alan Turing' }, cc: [{ address: 'maria@example.net', name: 'Maria Lopez' }], subject: 'Re: Offsite plans', date: at(7, 15), inReplyTo: 'offsite-1@example.net', references: ['offsite-1@example.net'], text: 'Thursday and Friday are fine by me.\n\nAlan' });
  await mail({ from: { address: 'admin@wren.test', name: 'Ada Admin' }, subject: 'Draft: conference talk outline', date: at(1, 18), text: 'Outline:\n1. Why mail still matters\n2. ...' });
  // Invitations and PGP need a Wren with its JMAP extension (genisis-lab/mail docs/jmap.md); without it they're skipped.
  try {
    // An invitation to answer (Wren's JMAP extension shows it to apps), three days ahead.
    const stamp = (d: Date) => d.toISOString().replace(/[-:]/g, '').replace(/\.\d{3}/, '');
    const meeting = new Date(Date.now() + 3 * day); meeting.setUTCHours(16, 0, 0, 0);
    const ics = ['BEGIN:VCALENDAR', 'METHOD:REQUEST', 'BEGIN:VEVENT', 'UID:planning-review@northwind.example', `DTSTART:${stamp(meeting)}`, `DTEND:${stamp(new Date(meeting.getTime() + 45 * 60_000))}`,
      'ORGANIZER;CN=Maya Chen:mailto:maya@northwind.example', 'ATTENDEE;PARTSTAT=NEEDS-ACTION;RSVP=TRUE:mailto:admin@wren.test', 'SUMMARY:Planning review', 'LOCATION:Room 4, Harbour Office', 'STATUS:CONFIRMED', 'END:VEVENT', 'END:VCALENDAR'].join('\r\n');
    await mail({ from: { address: 'maya@northwind.example', name: 'Maya Chen' }, subject: 'Invitation: Planning review', date: at(0, 8), text: 'Maya Chen invited you to Planning review.', calendar: { method: 'REQUEST', content: ics } });
    // PGP: Ada's key backed up in Wren (the app restores it with this passphrase), and mail encrypted or signed with it.
    const ada = await openpgp.generateKey({ userIDs: [{ name: 'Ada Admin', email: 'admin@wren.test' }], passphrase: 'wren demo passphrase', format: 'armored' });
    const check = (r: any) => { if (r.status >= 300) throw new Error(JSON.stringify(r.body)); };
    check(await h.call('PUT', '/api/me/pgp/backup', { armored: ada.privateKey }));
    check(await h.call('PUT', '/api/me/pgp/published', { armored: ada.publicKey }));
    const adaKey = await openpgp.readKey({ armoredKey: ada.publicKey });
    const person = async (name: string, email: string) => {
      const { privateKey, publicKey } = await openpgp.generateKey({ userIDs: [{ name, email }], format: 'object' });
      check(await h.call('POST', '/api/me/pgp/keys', { armored: publicKey.armor() }));
      return privateKey;
    };
    const alan = await person('Alan Turing', 'alan@example.org');
    const margaret = await person('Margaret Hamilton', 'margaret@hamilton.example');
    const secret = await openpgp.encrypt({ message: await openpgp.createMessage({ text: 'Ada,\n\nThe new settings for Thursday, between us:\n\nRotor order: III, I, II\nRing settings: 07 13 22\n\nAlan' }), encryptionKeys: adaKey, signingKeys: alan });
    await mail({ from: { address: 'alan@example.org', name: 'Alan Turing' }, subject: 'Cipher settings', date: at(0, 7), text: secret });
    // PGP/MIME (RFC 3156), as other mail apps send it: encrypted, and signed.
    const raw = async (from: string, subject: string, hour: number, type: string, parts: string[]) => {
      const head = [`From: ${from}`, 'To: Ada Admin <admin@wren.test>', `Subject: ${subject}`, `Date: ${at(0, hour).toUTCString()}`, `Message-ID: <${hour}-pgp@example.com>`, 'MIME-Version: 1.0', `Content-Type: ${type}; boundary="part"`, ''];
      await ingest(Buffer.from([...head, ...parts.flatMap((p) => ['--part', p]), '--part--', ''].join('\r\n')), { rcptTo: ['admin@wren.test'], source: 'test' });
    };
    const launch = await openpgp.encrypt({ message: await openpgp.createMessage({ text: 'Content-Type: text/plain; charset=utf-8\r\n\r\nThe launch window moved to 14:05. Same plan otherwise.\r\n' }), encryptionKeys: adaKey });
    await raw('Katherine Johnson <katherine@example.com>', 'Launch window', 6, 'multipart/encrypted; protocol="application/pgp-encrypted"',
      ['Content-Type: application/pgp-encrypted\r\n\r\nVersion: 1\r\n', `Content-Type: application/octet-stream; name="encrypted.asc"\r\nContent-Disposition: inline; filename="encrypted.asc"\r\n\r\n${launch}`]);
    const signedPart = 'Content-Type: text/plain; charset=utf-8\r\n\r\nThe status page is updated. Items 4 and 7 are done.\r\n';
    const signature = await openpgp.sign({ message: await openpgp.createMessage({ binary: Buffer.from(signedPart) }), signingKeys: margaret, detached: true });
    await raw('Margaret Hamilton <margaret@hamilton.example>', 'Status page updated', 5, 'multipart/signed; micalg=pgp-sha512; protocol="application/pgp-signature"',
      [signedPart, `Content-Type: application/pgp-signature; name="signature.asc"\r\nContent-Disposition: attachment; filename="signature.asc"\r\n\r\n${signature}`]);
  } catch (err) {
    console.log('No invitation or PGP mail:', err);
  }
  // Read, flagged and labelled, so the list shows a mix.
  for (const r of all<{ id: number; subject: string }>('SELECT id, subject FROM messages')) {
    if (/Quarterly|Weekly|variable|Welcome/i.test(r.subject)) run('UPDATE messages SET is_read = 1 WHERE id = ?', [r.id]);
    if (/Launch/.test(r.subject)) run('UPDATE messages SET is_starred = 1 WHERE id = ?', [r.id]);
    if (/Budget|Offsite/.test(r.subject)) run('UPDATE messages SET is_starred = 1 WHERE id = ?', [r.id]); // $flagged
    if (/Notes on the Analytical|Quarterly|Budget/.test(r.subject)) run('UPDATE messages SET is_important = 1 WHERE id = ?', [r.id]); // $important
    if (/^Draft: /.test(r.subject)) run("UPDATE messages SET folder = 'drafts', is_read = 1 WHERE id = ?", [r.id]);
  }
  // A saved contact, for address suggestions (servers with JMAP Contacts).
  await h.call('POST', '/api/contacts', { email: 'grace.hopper@navy.example', name: 'Grace Brewster Hopper' });
  // For a newer Wren (its JMAP extension lists "features"): mail for the inbox tabs, a one-time code, mail that fakes
  // your own domain, spam with its reasons, sent mail with a private link and a follow-up nudge, and saved replies.
  // The tabs start off, so the earlier screens show the whole Inbox; the app's walk turns them on for its own shots.
  try {
    const uid = get<{ id: number }>('SELECT id FROM users WHERE email = ?', ['admin@wren.test'])!.id;
    const grace = [{ address: 'grace@example.com', name: 'Grace Hopper' }];
    const maria = [{ address: 'maria@example.net', name: 'Maria Lopez' }];
    await mail({ from: { address: 'no-reply@accounts.example', name: 'Example Accounts' }, subject: 'Your sign-in code', date: at(0, 8), text: 'Your sign-in code is 482913. It expires in 10 minutes.' });
    await mail({ from: { address: 'it@wren.test', name: 'IT Desk' }, subject: 'Your password expires today', date: at(0, 6), text: 'Sign in at the link below today to keep your account.' });
    await mail({ from: { address: 'prize@lucky-draw.example', name: 'Lucky Draw' }, subject: 'You have won a cruise', date: at(1, 3), text: 'Claim your prize now.' });
    // Mail from your own address doesn't come in this way, so these two arrive from the other person and become Ada's below.
    await mail({ from: grace[0], subject: 'Salary review notes', date: at(1, 9), text: 'Grace, the notes for Thursday. The link stops working in a week.' });
    await mail({ from: maria[0], subject: 'Contract draft for review', date: at(4, 10), text: 'Maria, could you look at the contract draft by Friday?' });
    const id = (subject: string) => get<{ id: number }>('SELECT id FROM messages WHERE user_id = ? AND subject = ?', [uid, subject])!.id;
    run("UPDATE messages SET category = 'promotions' WHERE user_id = ? AND subject IN ('Your spring catalogue', 'This week: variable fonts, explained')", [uid]);
    run("UPDATE messages SET category = 'updates' WHERE user_id = ? AND subject IN ('Confirm your statement', 'Your sign-in code')", [uid]);
    run("UPDATE messages SET otp = '482913' WHERE id = ?", [id('Your sign-in code')]);
    run(`UPDATE messages SET auth_results = '{"spf":"fail","dkim":"none","dmarc":"fail"}' WHERE id = ?`, [id('Your password expires today')]);
    run(`UPDATE messages SET folder = 'spam', spam_score = 8.4, auth_results = '{"spf":"softfail","dkim":"none","dmarc":"none","reasons":"New sender domain; links to a lookalike site"}' WHERE id = ?`, [id('You have won a cruise')]);
    for (const [subject, to] of [['Salary review notes', grace], ['Contract draft for review', maria]] as const) {
      run("UPDATE messages SET direction = 'out', folder = 'sent', is_read = 1, from_addr = 'admin@wren.test', from_name = 'Ada Admin', to_json = ? WHERE id = ?", [JSON.stringify(to), id(subject)]);
    }
    run('INSERT INTO private_links (user_id, message_id, days, expires_at, created_at) VALUES (?, ?, 7, ?, ?)', [uid, id('Salary review notes'), Date.now() + 6 * day, Date.now() - day]);
    run('UPDATE messages SET nudged_at = ? WHERE id = ?', [Date.now() - 3_600_000, id('Contract draft for review')]);
    const wren = await h.app.request('/jmap/api', { method: 'POST', headers: { Authorization: `Bearer ${key}`, 'Content-Type': 'application/json' }, body: JSON.stringify({ using: ['urn:ietf:params:jmap:core', 'https://github.com/genisis-lab/mail/jmap'], methodCalls: [['Preferences/set', { accountId: 'u1', update: { singleton: { inboxTabs: false } } }, '0']] }) });
    if (!JSON.stringify(await wren.json()).includes('"updated"')) throw new Error('inbox tabs not turned off');
    for (const reply of [{ name: 'Thanks, got it', html: '<p>Thanks, got it. I’ll get back to you by Friday.</p>' }, { name: 'Out next week', html: '<p>I’m out next week. <b>Grace</b> can help while I’m away.</p>' }]) {
      const r = await h.call('POST', '/api/me/saved-replies', reply);
      if (r.status >= 300) throw new Error(JSON.stringify(r.body));
    }
  } catch (err) {
    console.log('No mail for a newer Wren:', err);
  }
  // Wren's other pages (contacts, calendar, packages, subscriptions, filters, aliases, saved searches): a package on
  // its way, newsletters with an unsubscribe link, two events, a group, a saved search, a filter, a blocked sender and
  // a sign-up address. Each is skipped on a server without it.
  try {
    const uid = get<{ id: number }>('SELECT id FROM users WHERE email = ?', ['admin@wren.test'])!.id;
    await mail({ from: { address: 'orders@shoes.example', name: 'Shoe Shop' }, subject: 'Your order has shipped', date: at(1, 11), text: 'Your running shoes are on the way with UPS. Tracking number 1Z999AA10123456784.' });
    const shipped = get<{ id: number }>('SELECT id FROM messages WHERE user_id = ? AND subject = ?', [uid, 'Your order has shipped'])!.id;
    const today = Date.UTC(new Date().getUTCFullYear(), new Date().getUTCMonth(), new Date().getUTCDate());
    const parcel = { site: 'shoes.example', scope: 'shoes.example', status: 'in_transit', eta: today + 2 * day, merchant: 'Shoe Shop', carrier: 'ups', tracking: '1Z999AA10123456784', order: 'SS-1042', item: 'Trail running shoes', items: 1 };
    run('UPDATE messages SET parcel = ? WHERE id = ?', [JSON.stringify(parcel), shipped]);
    run("UPDATE messages SET list_unsubscribe = '<mailto:leave@news.example>' WHERE user_id = ? AND subject IN ('Your spring catalogue', 'This week: variable fonts, explained')", [uid]);
  } catch (err) {
    console.log('No package or subscriptions:', err);
  }
  {
    const seed = async (what: string, path: string, data: unknown) => {
      const r = await h.call('POST', path, data);
      if (r.status >= 300) console.log(`No ${what}:`, JSON.stringify(r.body));
    };
    const hour = 3_600_000;
    const today = Date.UTC(new Date().getUTCFullYear(), new Date().getUTCMonth(), new Date().getUTCDate());
    await seed('event', '/api/calendar/events', { title: 'Planning review', start: today + 2 * day + 14 * hour, end: today + 2 * day + 15 * hour, location: 'Room 4' });
    await seed('event', '/api/calendar/events', { title: 'Team offsite', allDay: true, start: today + 9 * day, end: today + 11 * day });
    await seed('group', '/api/contacts/groups', { name: 'Team', members: [{ address: 'grace@example.com', name: 'Grace Hopper' }, { address: 'maria@example.net', name: 'Maria Lopez' }] });
    await seed('saved search', '/api/me/saved-searches', { name: 'With attachments', query: 'has:attachment' });
    await seed('filter', '/api/filters', { criteria: { from: 'news@' }, actions: { skipInbox: true, markRead: true } });
    await seed('blocked sender', '/api/blocked', { pattern: '@lucky-draw.example' });
    await seed('sign-up address', '/api/me/aliases/throwaway', { label: 'shoe-shop', description: 'Signed up for the newsletter' });
  }
  // Nearly full, so the storage warning shows.
  const used = get<{ used_bytes: number }>('SELECT used_bytes FROM users WHERE email = ?', ['admin@wren.test'])!.used_bytes;
  run('UPDATE users SET quota_bytes = ? WHERE email = ?', [Math.ceil(used / 0.93), 'admin@wren.test']);
  // A label on a few conversations, so rows show it.
  try {
    const uid = get<{ id: number }>('SELECT id FROM users WHERE email = ?', ['admin@wren.test'])!.id;
    run('INSERT OR IGNORE INTO labels (user_id, name, color, position, created_at) VALUES (?, ?, ?, 0, ?)', [uid, 'Finance', '#0a7ea4', Date.now()]);
    const label = get<{ id: number }>('SELECT id FROM labels WHERE user_id = ? AND name = ?', [uid, 'Finance'])!.id;
    for (const r of all<{ id: number; subject: string }>('SELECT id, subject FROM messages WHERE user_id = ?', [uid])) {
      if (/Quarterly|Budget/.test(r.subject)) run('INSERT OR IGNORE INTO message_labels (message_id, label_id) VALUES (?, ?)', [r.id, label]);
    }
  } catch (err) { console.log('No label:', err); }
  const jmap = (calls: any[]) => h.app.request('/jmap/api', { method: 'POST', headers: { Authorization: `Bearer ${key}`, 'Content-Type': 'application/json' }, body: JSON.stringify({ using: ['urn:ietf:params:jmap:core', 'urn:ietf:params:jmap:mail'], methodCalls: calls }) });
  const acct = 'u1';
  await jmap([['Mailbox/set', { accountId: acct, create: { a: { name: 'Work' }, b: { name: 'Travel' } } }, '0']]);
  // A second person, for the app's All Inboxes.
  await h.call('POST', '/api/admin/users', { email: 'sam@wren.test', name: 'Sam Lee', password: 'sam has a long password' });
  await h.login('sam@wren.test', 'sam has a long password');
  const key2 = (await h.call('POST', '/api/account/api-keys', { name: 'Mac', scope: 'mail' })).body.key;
  const samMail = async (m: any) => {
    const { raw } = await buildMime({ to: [{ address: 'sam@wren.test', name: 'Sam Lee' }], ...m });
    await ingest(raw, { rcptTo: ['sam@wren.test'], source: 'test' });
  };
  await samMail({ from: { address: 'dorothy@example.com', name: 'Dorothy Vaughan' }, subject: 'FORTRAN workshop slides', date: at(0, 8), text: 'Sam, the slides for Thursday are ready. Can you check the exercises?\n\nDorothy' });
  await samMail({ from: { address: 'mary@example.com', name: 'Mary Jackson' }, subject: 'Wind tunnel booking', date: at(2, 14), text: 'Booked the tunnel for Tuesday at 10.' });
  // The address the app signs in to, which the session's URLs must match: the app sends its password nowhere else.
  // (The Worker learns it from each request; this test server calls the app directly, so it's set here.)
  config.publicUrl = 'http://127.0.0.1:8787';
  fs.writeFileSync('.github/screens/creds.json', JSON.stringify({ key, key2 }));
  const server = http.createServer(async (req, res) => {
    const chunks: Buffer[] = [];
    for await (const c of req) chunks.push(c as Buffer);
    const headers: Record<string, string> = {};
    for (const [k, v] of Object.entries(req.headers)) if (typeof v === 'string') headers[k] = v;
    const r = await h.app.request(req.url!, { method: req.method, headers, body: chunks.length ? Buffer.concat(chunks) : undefined });
    res.writeHead(r.status, Object.fromEntries(r.headers));
    if (r.body && (r.headers.get('content-type') ?? '').includes('event-stream')) {
      // Stream the push channel as it comes.
      const reader = r.body.getReader();
      req.on('close', () => reader.cancel().catch(() => {}));
      for (;;) { const { done, value } = await reader.read(); if (done) break; res.write(value); }
      res.end();
      return;
    }
    res.end(Buffer.from(await r.arrayBuffer()));
  });
  await new Promise<void>((ok) => server.listen(8787, '127.0.0.1', ok));
  await new Promise(() => {});
});
