const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const { randomUUID } = require('node:crypto');

const script = fs.readFileSync(__dirname + '/Code.gs', 'utf8');
const { createMock, url } = require('./mock');

function setup(now) {
  const { app, book, sheets, isLocked } = createMock(now);
  vm.runInNewContext(script, app);
  const sheet = book.getSheetByName;
  const code = () => sheet('Kết nối iPhone').rows[1][0];
  app.connectPhone();
  const token = code().split('#')[1];
  function post(changes = {}) {
    const contents = JSON.stringify({ token, notices: [], assets: [], deletedIDs: [], ...changes });
    const result = app.doPost({ postData: { contents } });
    assert.equal(isLocked(), false);
    const reply = JSON.parse(result.text);
    assert.equal(reply.version, 4);
    return reply;
  }
  function sync(changes) {
    assert.deepEqual(post(changes), { ok: true, version: 4, spreadsheetName: 'Sổ của tôi' });
  }
  return { app, book, sheet, post, sync, code, sheets };
}

function notice(id, amount = 100, changes = {}) {
  return { id, amount, bank: 'Ngân hàng Mây', direction: 'incoming', time: Date.parse('2025-12-31T17:00:00Z'),
    memo: 'Tiền nhà', status: 'Đã tính', ...changes };
}

test('wrong or rotated code changes nothing and successful sync removes only the temporary tab', () => {
  const { app, sheet, sheets, post, sync, code } = setup();
  const first = code();
  assert.ok(first.startsWith(url + '#'));
  app.connectPhone();
  assert.ok(code() === first);
  app.rotateCode();
  assert.ok(code() !== first);
  for (const token of [null, '', 'wrong', first.split('#')[1]]) {
    const result = post({ token, notices: [notice('x')] });
    assert.deepEqual(Object.keys(result).sort(), ['code', 'error', 'ok', 'version']);
    assert.equal(result.code, 'token');
    assert.equal(result.ok, false);
    assert.equal(sheets.length, 1);
  }
  assert.ok(!app.doGet().text.includes(code()));
  sync({ token: code().split('#')[1] });
  assert.equal(sheet('Kết nối iPhone'), undefined);
  app.connectPhone();
  const second = code();
  sync({ token: second.split('#')[1] });
  app.connectPhone();
  assert.ok(code() === second);
  assert.match(sheet('Kết nối iPhone').rows[0][0], /iPhone.*iPad/);
});

test('an existing ledger with a changed or missing header blocks every write', () => {
  const { app, sync, post, sheet, sheets } = setup();
  sync({ notices: [notice('keep')] });
  app.connectPhone();
  const ledger = sheet('Giao dịch');
  const header = [...ledger.rows[0]];
  for (const column of [0, 7, 8, null]) {
    ledger.rows[0] = [...header];
    if (column === null) ledger.rows[0] = [];
    else ledger.rows[0][column] += ' ';
    const before = structuredClone(sheets.map(tab => tab.rows));
    const result = post({ notices: [notice('new')], deletedIDs: ['keep'],
      assets: [{ name: 'Vàng', amount: 20, percent: 100, updated: 0 }] });
    assert.equal(result.ok, false);
    assert.equal(result.code, 'layout');
    assert.deepEqual(sheets.map(tab => tab.rows), before);
  }
});

test('failures distinguish busy, token, malformed data and write errors', () => {
  const { app, post, book } = setup();
  const lock = app.LockService.getScriptLock();
  lock.tryLock();
  const busy = JSON.parse(app.doPost({}).text);
  assert.equal(busy.code, 'busy');
  assert.equal(busy.version, 4);
  lock.releaseLock();
  assert.equal(post({ token: 'wrong' }).code, 'token');
  assert.equal(JSON.parse(app.doPost({ postData: { contents: '{' } }).text).code, 'data');
  assert.equal(post({ notices: [null] }).code, 'data');
  assert.equal(post({ assets: [{}] }).code, 'data');
  book.insertSheet = () => { throw new Error('unavailable'); };
  assert.equal(post().code, 'write');
});

test('ledger writes only changed runs and appends new IDs together', () => {
  const { sync, sheet } = setup();
  const notices = ['a', 'b', 'c', 'd', 'e'].map(id => notice(id, 100, { memo: '=literal' }));
  sync({ notices });
  const ledger = sheet('Giao dịch');
  assert.equal(ledger.rows[0][8], 'Danh mục');
  ledger.rows[0][9] = 'extra';
  ledger.rows[1][6] = '=literal'; // Sheets can strip the escape apostrophe on read.
  ledger.writes.length = 0;
  sync({ notices });
  assert.deepEqual(ledger.writes, []);
  notices[1].amount++;
  notices[2].time += 1000;
  notices[4].category = 'Lương';
  notices.push(notice('f'), notice('g'));
  sync({ notices });
  assert.deepEqual(ledger.writes, [[3, 1, 2, 9], [6, 1, 1, 9], [7, 1, 2, 9]]);
  assert.equal(ledger.rows[5][8], 'Lương');
  assert.equal(ledger.rows[0][9], 'extra');
});

test('retry initializes an owned ledger left blank by a failed header write', () => {
  const { book, sync, post, sheet } = setup();
  const insert = book.insertSheet.bind(book);
  book.insertSheet = name => {
    const tab = insert(name);
    if (name === 'Giao dịch') {
      const range = tab.getRange.bind(tab);
      tab.getRange = (...args) => {
        const cells = range(...args);
        cells.setValues = () => { tab.getRange = range; throw Error('interrupted'); };
        return cells;
      };
    }
    return tab;
  };
  assert.equal(post().code, 'write');
  assert.equal(sheet('Giao dịch').getLastRow(), 0);
  sync({ notices: [notice('new')] });
  assert.equal(sheet('Giao dịch').rows[1][0], 'new');
});

test('every managed copy follows the phone after sorting and reports count once', () => {
  const { sync, sheet } = setup();
  const gold = goldBook();
  sync({ notices: [notice('one')], gold });
  const ledger = sheet('Giao dịch'), trades = sheet('Vàng');
  ledger.rows.push([...ledger.rows[1], 'keep']);
  trades.rows.push([...trades.rows[1].slice(0, 9), 'receipt']);
  gold.trades[0].note = 'new';
  sync({ notices: [notice('one', 42)], gold });
  [ledger.rows[1], ledger.rows[2]] = [ledger.rows[2], ledger.rows[1]];
  sync({});
  assert.equal(sheet('Báo cáo').rows[1][1], 42);
  assert.deepEqual(ledger.rows.slice(1).map(row => row[4]), [42, 42]);
  assert.equal(ledger.rows[1][9], 'keep');
  assert.equal(trades.rows.at(-1)[8], 'new');
  assert.equal(trades.rows.at(-1)[9], 'receipt');
});

for (const tabName of ['Giao dịch', 'Vàng', 'Tín dụng']) {
  test(tabName + ' stops a write if a column is inserted while formatting', () => {
    const { sync, post, sheet } = setup();
    const gold = goldBook(), credits = [{ kind: 'loan', name: 'Xe', owed: 100, updated: 0 }];
    sync({ notices: [notice('one')], gold, credits });
    const tab = sheet(tabName);
    interceptOnce(tab, 'setNumberFormat', r => r === 2, () => {
      for (const row of tab.rows) row.splice(2, 0, 'receipt');
    });
    gold.trades[0].note = 'changed';
    credits[0].owed = 50;
    assert.equal(post({ notices: [notice('one', 42)], gold, credits }).code, 'busy');
    assert.equal(tab.rows[1][2], 'receipt');
  });
}

for (const name of ['Giao dịch', 'Vàng']) {
  for (const remove of [true, false]) {
    test(name + ' rechecks the header after the last ' + (remove ? 'ID' : 'append') + ' check', () => {
      const { sync, post, sheet } = setup();
      const gold = goldBook();
      sync({ notices: [notice('one')], gold });
      const tab = sheet(name);
      const before = tab.rows.slice(1).map(row => row.slice());
      interceptOnce(tab, remove ? 'getValues' : 'isBlank',
        (r, c, h, w) => r > 1 && c === 1 && w === (remove ? 1 : 9),
        () => { tab.rows[0].splice(3, 0, 'inserted'); });
      gold.deletedIDs = remove ? ['buy'] : [];
      gold.trades = remove ? [] : [{ ...gold.trades[0], id: 'new' }];
      const changes = name === 'Vàng' ? { gold } : remove ? { deletedIDs: ['one'] } : { notices: [notice('new')] };
      assert.equal(post(changes).code, 'busy');
      assert.deepEqual(tab.rows.slice(1), before);
    });
  }
}

test('credits recheck before clearing stale rows', () => {
  const { sync, post, sheet } = setup();
  sync({ credits: [{ kind: 'loan', name: 'Xe', owed: 100, updated: 0 }] });
  const tab = sheet('Tín dụng');
  tab.setFrozenRows = () => { tab.rows[0].unshift('receipt'); };
  assert.equal(post({ credits: [] }).code, 'busy');
  assert.equal(tab.rows[1][2], 100);
});

test('unsafe monetary values reject the entire request before any write', () => {
  const { post, sheets } = setup();
  const unsafe = Number.MAX_SAFE_INTEGER + 1, gold = goldBook();
  for (const invalid of [
    { notices: [notice('one', unsafe)] }, { notices: [notice('one', 1.5)] },
    { assets: [{ amount: unsafe, percent: 100, updated: 0 }] },
    { gold: { ...gold, cost: unsafe } }, { gold: { ...gold, unrealised: -unsafe } },
    { gold: { ...gold, trades: [{ ...gold.trades[0], pricePerChi: unsafe }] } },
    { gold: { ...gold, trades: [{ ...gold.trades[0], total: unsafe }] } },
    { credits: [{ kind: 'loan', name: 'Xe', owed: unsafe, updated: 0 }] }
  ]) {
    assert.equal(post(invalid).code, 'data');
    assert.equal(sheets.length, 1);
  }
});

test('a moved deletion stops the entire run until retry', () => {
  const { sync, post, sheet } = setup();
  sync({ notices: ['a', 'b', 'c', 'd', 'e'].map(id => notice(id)) });
  const ledger = sheet('Giao dịch');
  const range = ledger.getRange.bind(ledger);
  ledger.getRange = (row, column, height, width) => {
    const result = range(row, column, height, width);
    if (row === 2 && width === 9) {
      const read = result.getValues;
      result.getValues = () => {
        const snapshot = read();
        ledger.rows[3][0] = 'replacement';
        ledger.getRange = range;
        return snapshot;
      };
    }
    return result;
  };
  const request = { deletedIDs: ['a', 'b', 'c', 'd', 'e'] };
  assert.equal(post(request).code, 'busy');
  assert.deepEqual(ledger.deletions, []);
  sync(request);
  assert.deepEqual(ledger.deletions, [[5, 2], [2, 2]]);
  assert.deepEqual(ledger.rows.slice(1).map(row => row[0]), ['replacement']);
});

test('category spending uses counted IDs once, phone month and year, and clears stale rows', () => {
  const { sync, sheet } = setup(Date.parse('2026-02-01T00:00:00Z'));
  const expense = (id, amount, category, fields) => notice(id, amount, {
    direction: 'outgoing', bank: 'Nhập tay', category, time: Date.parse('2026-01-31T17:00:00Z'), ...fields
  });
  sync({ notices: [
    expense('one', 25, 'Ăn uống'), expense('two', 15, 'Ăn uống'), expense('other', 10),
    expense('jan', 70, '=1+1', { time: Date.parse('2026-01-31T16:59:59Z') }),
    expense('old', 250, 'Cũ', { time: Date.parse('2025-12-31T16:59:59Z') }),
    expense('dup', 90, 'Bỏ', { status: 'Có thể trùng' }),
    expense('review', 80, 'Bỏ', { status: 'Cần xem lại' }), notice('income')
  ], timeZone: 'Asia/Ho_Chi_Minh' });
  const ledger = sheet('Giao dịch');
  assert.equal(ledger.rows[1][2], 'Nhập tay');
  assert.equal(ledger.rows[4][8], "'=1+1");
  ledger.rows.push([...ledger.rows[1]], ['', ...ledger.rows[1].slice(1)]);
  sync({});
  const report = sheet('Báo cáo');
  const monthly = () => report.getRange(2, 20, 2, 3).getValues();
  assert.deepEqual(monthly(), [['Ăn uống', 40, 0.8], ['Chưa phân loại', 10, 0.2]]);
  assert.deepEqual(report.getRange(2, 24, 3, 2).getValues(), [["'=1+1", 70], ['Ăn uống', 40], ['Chưa phân loại', 10]]);
  assert.deepEqual(report.formats[1].slice(19, 22), ['@', '#,##0', '0%']);
  sync({ deletedIDs: ['one', 'two'] });
  assert.deepEqual(monthly(), [['Chưa phân loại', 10, 1], ['', '', '']]);
  assert.equal(report.rows[3][23], '');
});

test('category shares allocate whole percentages and expand beyond the initial sheet height', () => {
  const { sync, sheet } = setup(Date.parse('2026-01-20T00:00:00Z'));
  const notices = Array.from({ length: 25 }, (_, i) =>
    notice('row' + i, 1, { direction: 'outgoing', category: 'Khoản ' + i }));
  sync({ notices: notices.slice(0, 3) });
  const report = sheet('Báo cáo');
  for (const column of [22, 26]) {
    assert.deepEqual(report.getRange(2, column, 3, 1).getValues(), [[0.34], [0.33], [0.33]]);
  }
  sync({ notices });
  assert.equal(report.rows[25][20], 1);
  assert.equal(report.rows[25][25], 0.04);
});

test('reports ignore copied IDs and manual rows even with counted status', () => {
  const { sync, sheet } = setup();
  sync({ notices: [notice('one', 70)] });
  const ledger = sheet('Giao dịch');
  const row = ledger.rows[1];
  ledger.rows.push([...row], ['', ...row.slice(1)]);
  sync({});
  const totals = sheet('Báo cáo').rows[1];
  for (const column of [1, 6, 11]) assert.equal(totals[column], 70);
  assert.equal(ledger.rows.length, 4);
});

test('refresh clears stale report and asset values only inside managed ranges', () => {
  const { sync, sheet } = setup();
  const assets = [{ name: 'Vàng', amount: 20, percent: 100, updated: 0 }];
  sync({ notices: [notice('a')], assets });
  const report = sheet('Báo cáo');
  const portfolio = sheet('Tài sản');
  report.rows[14] = Array(19).fill('=1+1');
  portfolio.rows[5] = Array(5).fill('note');
  sync({ deletedIDs: ['a'], assets });
  assert.deepEqual(report.rows[14], [
    '', '', '', '', '=1+1', '', '', '', '', '=1+1', '', '', '', '', '=1+1', '', '', '', '=1+1'
  ]);
  assert.deepEqual(portfolio.rows[5], ['', '', '', '', 'note']);
});

test('report periods stay text and all three money columns have money format', () => {
  const { sync, sheet } = setup();
  sync({ notices: [notice('a')] });
  const formats = sheet('Báo cáo').formats[1];
  for (const start of [0, 5, 10]) {
    assert.deepEqual(formats.slice(start, start + 4), ['@', '#,##0', '#,##0', '#,##0']);
  }
});

test('phone time zone sets all periods and chart months, invalid or missing zones use the book', () => {
  const { sync, sheet } = setup(Date.parse('2025-12-31T17:00:00Z'));
  sync({ notices: [notice('boundary')], timeZone: 'America/Los_Angeles' });
  const report = sheet('Báo cáo');
  const periods = () => [0, 5, 10].map(column => report.rows[1][column]);
  const chart = () => report.charts[0].source.getValues();
  assert.deepEqual(periods(), ['12/2025', 'Q4/2025', '2025']);
  assert.equal(chart()[1][0], '01/2025');
  assert.deepEqual(chart()[12], ['12/2025', 100, 0]);
  for (const timeZone of ['Invalid/Place', '+01:00', 123, undefined]) {
    sync({ timeZone });
    assert.deepEqual(periods(), ['01/2026', 'Q1/2026', '2026']);
    assert.deepEqual(chart()[12], ['01/2026', 100, 0]);
  }
});

test('upserts follow sorted IDs, preserve extra columns and manual rows, keep user cells when deleting by ID', () => {
  const { sync, sheet, post } = setup();
  sync({ notices: [notice('a'), notice('b'), notice('c')] });
  const ledger = sheet('Giao dịch');
  assert.equal(ledger.hidden, 1);
  const [, a, b, c] = ledger.rows;
  a[9] = 'alpha';
  a[10] = '=1+1';
  b[9] = 'beta';
  const manual = ['', 'manual', '', '', 100, '', '=1+1', '', '', 'note'];
  ledger.rows.splice(1, 3, c, manual, b, a);
  sync({ notices: [notice('a', 42), notice('b', 55), notice('d')] });
  assert.deepEqual(ledger.rows.slice(1).map(r => [r[0], r[4], r[9]]), [
    ['c', 100, undefined], ['', 100, 'note'], ['b', 55, 'beta'], ['a', 42, 'alpha'], ['d', 100, undefined]
  ]);
  assert.equal(ledger.rows[2][6], '=1+1');
  assert.equal(post({ token: 'wrong', deletedIDs: ['b'] }).ok, false);
  const before = structuredClone(ledger.rows);
  sync({});
  assert.deepEqual(ledger.rows, before);
  sync({ deletedIDs: ['a', 'c', '', 'unknown'] });
  assert.deepEqual(ledger.rows.slice(1).map(r => r[0]), ['', 'b', '', 'd']);
  assert.deepEqual(ledger.rows[3], [...Array(9).fill(''), 'alpha', '=1+1']);
  assert.equal(ledger.rows[2][9], 'beta');
});

test('foreign names and renamed app sheets stay separate', () => {
  const { sync, book, sheet } = setup();
  const foreign = ['Giao dịch', 'Báo cáo', 'Tài sản'].map(name => book.insertSheet(name));
  const assets = [{ name: 'Vàng', amount: 123, percent: 100, updated: Date.now() }];
  sync({ notices: [notice('x')], assets });
  for (const tab of foreign) {
    assert.deepEqual(tab.rows, []);
    assert.ok(sheet(tab.name + ' (app)'));
  }
  const ledger = sheet('Giao dịch (app)');
  ledger.name = 'Sổ riêng';
  sync({ notices: [notice('x', 321)] });
  assert.equal(ledger.rows[1][4], 321);
  assert.equal(sheet('Giao dịch (app)'), undefined);
});

test('dangerous text stays literal, timestamps are dates, empty assets preserve the previous snapshot', () => {
  const { sync, sheet } = setup();
  const names = ['=1+1', '+1', '-2', '@test'];
  const assets = names.map(name => ({ name, amount: 25, percent: 25, updated: Date.now() }));
  sync({ assets, notices: names.map(name => notice(name, 5, { memo: name, bank: name })) });
  const ledger = sheet('Giao dịch');
  const portfolio = sheet('Tài sản');
  for (let i = 1; i <= 4; i++) {
    const literal = "'" + names[i - 1];
    for (const j of [0, 2, 6]) assert.equal(ledger.rows[i][j], literal);
    assert.equal(portfolio.rows[i][0], literal);
    assert.ok(portfolio.rows[i][3] instanceof Date);
    assert.ok(ledger.rows[i][1] instanceof Date);
  }
  assert.deepEqual(portfolio.rows[5].slice(0, 3), ['Tổng', 100, 1]);
  const before = structuredClone(portfolio.rows);
  sync({});
  assert.deepEqual(portfolio.rows, before);
});

test('reports use local dates and counted ledger rows across reinstalls, with one live chart', () => {
  const { sync, sheet } = setup();
  sync({ notices: [
    notice('old', 80, { time: Date.parse('2025-12-31T16:59:59Z') }),
    notice('income', 300),
    notice('expense', 75, { direction: 'outgoing' }),
    notice('dup', 100, { status: 'Có thể trùng' }),
    notice('review', 100, { status: 'Cần xem lại' }),
    notice('later', 50, { direction: 'outgoing', time: Date.parse('2026-04-01T00:00:00Z') })
  ] });
  const report = sheet('Báo cáo');
  assert.deepEqual(sheet('Giao dịch').rows[5].slice(4, 7), ['', '', '']);
  assert.deepEqual(report.rows.slice(1, 4).map(row => row.slice(0, 4)), [
    ['04/2026', 0, 50, -50], ['01/2026', 300, 75, 225], ['12/2025', 80, 0, 80]
  ]);
  assert.deepEqual(report.rows[1].slice(5, 9), ['Q2/2026', 0, 50, -50]);
  assert.deepEqual(report.rows[2].slice(5, 9), ['Q1/2026', 300, 75, 225]);
  assert.deepEqual(report.rows[1].slice(10, 14), ['2026', 300, 125, 175]);
  assert.deepEqual(report.rows[2].slice(10, 14), ['2025', 80, 0, 80]);
  sync({});
  assert.deepEqual(report.rows[1].slice(10, 14), ['2026', 300, 125, 175]);
  sync({ deletedIDs: ['expense'] });
  assert.deepEqual(report.rows[1].slice(10, 14), ['2026', 300, 50, 250]);
  sync({ notices: [notice('recent', 17, { time: Date.now() })] });
  assert.equal(report.charts.length, 1);
  const chart = report.charts[0].source.getValues();
  assert.equal(chart.length, 13);
  assert.ok(chart[12][1] >= 17);
});

test('ledger expands past the initial row limit and repeated snapshots keep one row per ID', () => {
  const { sync, sheet } = setup();
  const notices = Array.from({ length: 40 }, (_, i) => notice('item' + i));
  sync({ notices });
  sync({ notices: notices.reverse() });
  assert.equal(sheet('Giao dịch').rows.length, 41);
});

test('malformed numeric fields cannot write formulas or delete rows', () => {
  const { sync, post, sheet } = setup();
  sync({ notices: [notice('kept')] });
  for (const invalid of [
    { notices: [notice('x', '=1+2')] },
    { assets: [{ name: 'X', amount: '=1+2', percent: 100, updated: Date.now() }] }
  ]) {
    assert.equal(post({ ...invalid, deletedIDs: ['kept'] }).ok, false);
    assert.equal(sheet('Giao dịch').rows[1][0], 'kept');
  }
});

function goldBook() {
  const buy = { id: 'buy', date: '2026-12-24', isBuy: true, kind: 'SJC', chi: 1.2345,
    pricePerChi: 12000000, total: 14814000, note: '=literal' };
  const sale = { ...buy, id: 'sale', isBuy: false, chi: 1, pricePerChi: 13000000,
    total: 13000000, realised: 1000000, note: 'Đã bán' };
  return { trades: [buy, sale], deletedIDs: [], sjc: 0.2345, ring: 0, cost: 2814000,
    value: 3048500, realised: 1000000, unrealised: 234500 };
}

test('gold writes real dates, numeric quantities, literal notes and the complete phone summary every sync', () => {
  const { book, sync, sheet } = setup();
  const foreign = book.insertSheet('Vàng');
  const gold = goldBook();
  sync({ gold });
  assert.deepEqual(foreign.rows, []);
  const tab = sheet('Vàng (app)');
  assert.equal(tab.hidden, 1);
  assert.deepEqual(tab.rows[1].slice(0, 9), ['buy', new Date('2026-12-23T17:00:00Z'), 'Mua',
    'SJC', 1.2345, 12000000, 14814000, '', "'=literal"]);
  assert.equal(tab.rows[2][2], 'Bán');
  assert.equal(tab.rows[2][7], 1000000);
  assert.deepEqual(tab.formats[1].slice(4, 8), ['0.####', '#,##0', '#,##0', '#,##0']);
  assert.deepEqual(tab.rows.slice(1, 7).map(row => row[11]), [0.2345, 0, 2814000, 3048500, 1000000, 234500]);
  tab.name = 'Sổ vàng';
  tab.writes.length = 0;
  tab.rows[1][8] = '=literal';
  sync({ gold });
  assert.deepEqual(tab.writes, [[1, 11, 7, 2]]);
  tab.writes.length = 0;
  gold.trades[1].note = 'Mới';
  sync({ gold });
  assert.deepEqual(tab.writes, [[3, 1, 1, 9], [1, 11, 7, 2]]);
  assert.equal(sheet('Vàng (app)'), undefined);
});

test('gold rejects invalid numbers and changed layouts before any sheet is written', () => {
  const { sync, post, sheet, sheets } = setup();
  const gold = goldBook();
  sync({ gold, notices: [notice('kept')] });
  const tab = sheet('Vàng');
  const attempt = payload => {
    const before = structuredClone(sheets.map(s => s.rows));
    const result = post({ gold: payload, deletedIDs: ['kept'] });
    assert.equal(result.ok, false);
    assert.deepEqual(sheets.map(s => s.rows), before);
    return result.code;
  };
  for (const invalid of [{ ...gold, sjc: '=1+1' }, { ...gold, deletedIDs: [null] },
    { ...gold, trades: [{ ...gold.trades[0], total: '=2' }] },
    { ...gold, trades: [{ ...gold.trades[0], date: 'bad' }] }]) {
    assert.equal(attempt(invalid), 'data');
  }
  for (const [row, column] of [[0, 0], [0, 8], [0, 11], [3, 10]]) {
    const old = tab.rows[row][column];
    tab.rows[row][column] = '';
    assert.equal(attempt(gold), 'goldLayout');
    tab.rows[row][column] = old;
  }
  tab.getMaxColumns = () => 11;
  assert.equal(attempt(gold), 'goldLayout');
});

test('gold follows sorted IDs, preserves manual cells, and clears only explicitly deleted trades', () => {
  const { sync, sheet } = setup();
  const gold = goldBook();
  const empty = { trades: [], deletedIDs: [], sjc: 0, ring: 0, cost: 0, value: 0, realised: 0, unrealised: 0 };
  sync({ gold: empty });
  assert.equal(sheet('Vàng'), undefined);
  sync({ gold, notices: [notice('buy')] });
  const tab = sheet('Vàng');
  tab.rows[1][9] = 'user';
  tab.rows[2][12] = '=1+1';
  tab.rows[3][1] = 'manual';
  const before = structuredClone(tab.rows);
  sync({});
  assert.deepEqual(tab.rows, before);
  sync({ gold: empty });
  sync({ gold: { ...empty, deletedIDs: ['unknown'] } });
  assert.deepEqual(tab.rows.map(row => row.slice(0, 11)), before.map(row => row.slice(0, 11)));
  assert.deepEqual(tab.rows.slice(1, 7).map(row => row[11]), [0, 0, 0, 0, 0, 0]);
  const ordered = tab.getRange(2, 1, 2, 9).getValues().reverse();
  tab.getRange(2, 1, 2, 9).setValues(ordered);
  const buy = { ...gold.trades[0], note: 'updated' };
  sync({ gold: { trades: [buy], deletedIDs: ['sale'], sjc: 1.2345, ring: 0, cost: 14814000, realised: 0 } });
  assert.deepEqual(tab.rows[1].slice(0, 9), Array(9).fill(''));
  assert.equal(tab.rows[1][9], 'user');
  assert.equal(tab.rows[2][8], 'updated');
  assert.equal(tab.rows[2][12], '=1+1');
  assert.equal(tab.rows[3][1], 'manual');
  assert.deepEqual(tab.rows.slice(1, 7).map(row => row[11]), [1.2345, 0, 14814000, '', 0, '']);
  sync({ gold: { ...empty, deletedIDs: ['buy', 'sale'] } });
  assert.deepEqual(tab.rows[2].slice(0, 9), Array(9).fill(''));
  assert.equal(sheet('Giao dịch').rows[1][0], 'buy');
  assert.deepEqual(tab.rows.slice(1, 7).map(row => row[11]), [0, 0, 0, 0, 0, 0]);
  assert.equal(tab.rows[2][12], '=1+1');
});

test('gold appends beyond summary and row limits, batches changes and rechecks IDs on deletion', () => {
  const { sync, post, sheet } = setup();
  const gold = goldBook();
  sync({ gold });
  const tab = sheet('Vàng');
  const extra = Array.from({ length: 30 }, (_, i) => ({ ...gold.trades[0], id: 'extra' + i }));
  gold.trades.push(...extra);
  tab.writes.length = 0;
  sync({ gold });
  assert.deepEqual(tab.writes, [[4, 1, 30, 9], [1, 11, 7, 2]]);
  tab.writes.length = 0;
  gold.trades[0].note = 'edited';
  gold.trades[1].note = 'edited';
  gold.value++;
  gold.unrealised++;
  sync({ gold });
  assert.deepEqual(tab.writes, [[2, 1, 2, 9], [1, 11, 7, 2]]);
  const range = tab.getRange.bind(tab);
  tab.getRange = (row, column, height, width) => {
    if (row === 4 && width === 1) tab.rows[4][0] = 'replacement';
    return range(row, column, height, width);
  };
  gold.deletedIDs = gold.trades.splice(2, 3).map(t => t.id);
  assert.equal(post({ gold }).code, 'busy');
  assert.deepEqual(tab.rows.slice(3, 6).map(row => row[0]), ['extra0', 'replacement', 'extra2']);
  sync({ gold });
  assert.deepEqual(tab.rows.slice(3, 6).map(row => row[0]), ['', 'replacement', '']);
});

for (const name of ['Giao dịch', 'Vàng']) {
  test(name + ' stops before overwriting sorted IDs or appending on a busy sync', () => {
    const { sync, post, sheet } = setup();
    const notices = ['a', 'b', 'c', 'd'].map(id => notice(id));
    const gold = goldBook();
    gold.trades.push(...['c', 'd'].map(id => ({ ...gold.trades[0], id })));
    sync({ notices, gold });
    const tab = sheet(name);
    const range = tab.getRange.bind(tab);
    tab.getRange = (row, column, height, width) => {
      const result = range(row, column, height, width);
      if (row === 2 && width === 9) {
        const read = result.getValues;
        result.getValues = () => {
          const snapshot = read();
          for (let i = 0; i < 9; i++) [tab.rows[3][i], tab.rows[4][i]] = [tab.rows[4][i], tab.rows[3][i]];
          tab.getRange = range;
          return snapshot;
        };
      }
      return result;
    };
    for (const i of [0, 2]) {
      notices[i].amount++;
      gold.trades[i].note = 'changed';
    }
    notices.push(notice('new'));
    gold.trades.push({ ...gold.trades[0], id: 'new' });
    tab.writes.length = 0;
    assert.equal(post({ notices, gold }).code, 'busy');
    assert.deepEqual(tab.writes, [[2, 1, 1, 9]]);
    assert.deepEqual(tab.rows.slice(3, 5).map(row => row[0]), ['d', 'c']);
    sync({ notices, gold });
    assert.equal(tab.rows[5][0], 'new');
  });
}

test('invalid counted direction, gold kind, quantity, price or conflicting IDs block all writes', () => {
  const { sync, post, sheets } = setup();
  const gold = goldBook();
  sync({ notices: [notice('keep')], gold });
  const before = structuredClone(sheets.map(tab => tab.rows));
  for (const payload of [
    { notices: [notice('keep')] },
    { notices: [notice('x', 5, { direction: 'unknown' })] },
    { gold: { ...gold, deletedIDs: ['buy'] } },
    ...[{ kind: 'unknown' }, { chi: -1 }, { chi: 0 }, { pricePerChi: 0 }, { pricePerChi: -1 }]
      .map(fields => ({ gold: { ...gold, trades: [{ ...gold.trades[0], ...fields }] } }))
  ]) {
    assert.equal(post({ deletedIDs: ['keep'], ...payload }).code, 'data');
    assert.deepEqual(sheets.map(tab => tab.rows), before);
  }
  sync({ notices: [notice('review', null, { direction: null, status: 'Cần xem lại' })] });
});

test('retry repairs interrupted gold initialization and final deletion', () => {
  const { book, post, sync, sheet } = setup();
  const insert = book.insertSheet.bind(book);
  function failSummaryOnce(tab) {
    const range = tab.getRange.bind(tab);
    tab.getRange = (...args) => {
      const result = range(...args);
      if (args[1] === 11) result.setValues = () => {
        tab.getRange = range;
        throw new Error('summary interrupted');
      };
      return result;
    };
  }
  book.insertSheet = name => {
    const tab = insert(name);
    if (name === 'Vàng') failSummaryOnce(tab);
    return tab;
  };
  const gold = goldBook();
  assert.equal(post({ gold }).code, 'write');
  sync({ gold });
  const tab = sheet('Vàng');
  assert.equal(tab.rows[1][11], gold.sjc);
  assert.equal(tab.rows[1][0], 'buy');
  failSummaryOnce(tab);
  const empty = { trades: [], deletedIDs: ['buy', 'sale'], sjc: 0, ring: 0, cost: 0, value: 0, realised: 0, unrealised: 0 };
  assert.equal(post({ gold: empty }).code, 'write');
  sync({ gold: empty });
  assert.equal(tab.rows[1][0], '');
  assert.equal(tab.rows[2][0], '');
  assert.deepEqual(tab.rows.slice(1, 7).map(row => row[11]), [0, 0, 0, 0, 0, 0]);
});

test('a mixed deletion run keeps a formula alone beyond column J', () => {
  const { sync, sheet } = setup();
  sync({ notices: ['a', 'b', 'c', 'd', 'e'].map(id => notice(id)) });
  const ledger = sheet('Giao dịch');
  ledger.rows[2][10] = '=""';
  ledger.rows[4][9] = 0;
  sync({ deletedIDs: ['a', 'b', 'c', 'd', 'e'] });
  assert.equal(ledger.rows.length, 3);
  assert.equal(ledger.rows[1][10], '=""');
  assert.equal(ledger.rows[2][9], 0);
  for (const row of ledger.rows.slice(1)) assert.deepEqual(row.slice(0, 9), Array(9).fill(''));
});

test('gold checks the last existing run separately from adjacent appends', () => {
  const { sync, sheet } = setup();
  const gold = goldBook();
  sync({ gold });
  const tab = sheet('Vàng');
  tab.writes.length = 0;
  gold.trades[1].note = 'edited';
  gold.trades.push({ ...gold.trades[0], id: 'new', kind: 'Nhẫn 9999' });
  sync({ gold });
  assert.deepEqual(tab.writes, [[3, 1, 1, 9], [4, 1, 1, 9], [1, 11, 7, 2]]);
});

function interceptOnce(tab, method, matches, act) {
  const range = tab.getRange.bind(tab);
  tab.getRange = (...args) => {
    const result = range(...args);
    if (matches(...args)) {
      const original = result[method].bind(result);
      result[method] = (...params) => {
        tab.getRange = range;
        const value = original(...params);
        act();
        return value;
      };
    }
    return result;
  };
}

test('sorting during receipt checks cannot delete a historical payment', () => {
  const { sync, post, sheet } = setup();
  sync({ notices: ['a', 'b', 'c'].map(id => notice(id)) });
  const tab = sheet('Giao dịch');
  tab.rows[3][9] = 'receipt';
  interceptOnce(tab, 'isBlank', (r, c) => r === 2 && c === 10, () => {
    [tab.rows[2], tab.rows[3]] = [tab.rows[3], tab.rows[2]];
  });
  assert.equal(post({ deletedIDs: ['a', 'b'] }).code, 'busy');
  assert.equal(tab.rows[2][0], 'c');
  assert.equal(tab.rows[2][9], 'receipt');
});

test('a new receipt after inspection prevents physical deletion', () => {
  const { sync, post, sheet } = setup();
  sync({ notices: [notice('a'), notice('b')] });
  const tab = sheet('Giao dịch');
  tab.rows[0][9] = 'receipts';
  interceptOnce(tab, 'isBlank', (r, c) => r === 2 && c === 10, () => { tab.rows[2][10] = 'new'; });
  assert.equal(post({ deletedIDs: ['a', 'b'] }).code, 'busy');
  assert.equal(tab.rows[2][10], 'new');
});

test('sorting while formatting a category prevents writing the old row', () => {
  const { sync, post, sheet } = setup();
  sync({ notices: [notice('a'), notice('b')] });
  const tab = sheet('Giao dịch');
  interceptOnce(tab, 'setNumberFormat', (r, c) => r === 2 && c === 9, () => {
    [tab.rows[1], tab.rows[2]] = [tab.rows[2], tab.rows[1]];
  });
  assert.equal(post({ notices: [notice('a', 42)] }).code, 'busy');
  assert.deepEqual(tab.rows.slice(1).map(row => row[0]), ['b', 'a']);
});

for (const name of ['Giao dịch', 'Vàng']) {
  for (const action of ['delete', 'update']) {
    test(name + ' stops ' + action + ' when the last record moves beyond the scan', () => {
      const { sync, post, sheet } = setup();
      const gold = goldBook();
      sync({ notices: [notice('a', 80000)], gold });
      const tab = sheet(name);
      const ledger = name === 'Giao dịch';
      const id = ledger ? 'a' : 'sale';
      if (!ledger) {
        tab.getRange(7, 1, 1, 9).setValues([tab.rows[2].slice(0, 9)]);
        tab.getRange(3, 1, 1, 9).clearContent();
      }
      const last = tab.getLastRow();
      const original = tab.rows[last - 1].slice(0, 9);
      const range = tab.getRange.bind(tab);
      tab.getRange = (r, c, h, w) => {
        if (r === 2 && c === 1 && w === 9) {
          tab.getRange = range;
          range(last, 1, 1, 9).clearContent();
          range(last + 2, 1, 1, 9).setValues([original]);
        }
        return range(r, c, h, w);
      };
      const remove = action === 'delete';
      const deletedIDs = remove ? [id] : [];
      const request = ledger ? { notices: remove ? [] : [notice(id, 70000)], deletedIDs } :
        { gold: { ...gold, trades: remove ? [] : [{ ...gold.trades[1], note: 'updated' }], deletedIDs } };
      assert.equal(post(request).code, 'busy');
      assert.deepEqual(tab.rows[last + 1].slice(0, 9), original);
      assert.equal(tab.rows.filter(row => row[0] === id).length, 1);
    });
  }

  test(name + ' preserves a manual row inserted at the append destination', () => {
    const { sync, post, sheet } = setup();
    const gold = goldBook();
    sync({ notices: [notice('a'), notice('b')], gold });
    const tab = sheet(name);
    interceptOnce(tab, 'getValues', (r, c, h, w) => r === 2 && w === 9, () => {
      (tab.rows[3] ??= [])[8] = 'manual';
    });
    gold.trades.push({ ...gold.trades[0], id: 'new' });
    assert.equal(post({ notices: [notice('new')], gold }).code, 'busy');
    assert.equal(tab.rows[3][8], 'manual');
  });
}

test('a receipt moved into K7:L7 after layout validation survives the summary rewrite', () => {
  const { sync, post, sheet } = setup();
  const gold = goldBook();
  sync({ gold });
  const tab = sheet('Vàng');
  const receipt = ['Biên nhận', 14814000];
  tab.getRange(8, 11, 1, 2).setValues([receipt]);
  interceptOnce(tab, 'getValues', (r, c) => r === 1 && c === 11, () => {
    [tab.rows[6], tab.rows[7]] = [tab.rows[7], tab.rows[6]];
  });
  assert.equal(post({ gold }).code, 'busy');
  assert.deepEqual(tab.rows[6].slice(10), receipt);
  assert.equal(tab.rows[7][11], 234500);
});

test('clearing a validated gold summary mid-sync stops the rewrite', () => {
  const { sync, post, sheet } = setup();
  const gold = goldBook();
  sync({ gold });
  const tab = sheet('Vàng');
  interceptOnce(tab, 'getValues', (r, c) => r === 1 && c === 11, () => {
    tab.getRange(1, 11, 7, 2).clearContent();
  });
  assert.equal(post({ gold }).code, 'busy');
  assert.ok(tab.getRange(1, 11, 7, 2).isBlank());
  sync({ gold });
});

test('a sale sorted into the gold append row survives', () => {
  const { sync, post, sheet } = setup();
  const gold = goldBook();
  sync({ gold });
  const tab = sheet('Vàng');
  interceptOnce(tab, 'getValues', (r, c, h, w) => r === 2 && w === 9, () => {
    for (let i = 0; i < 9; i++) [tab.rows[2][i], tab.rows[3][i]] = ['', tab.rows[2][i]];
  });
  gold.trades.push({ ...gold.trades[0], id: 'new' });
  assert.equal(post({ gold }).code, 'busy');
  assert.equal(tab.rows[3][0], 'sale');
  assert.equal(tab.rows[3][7], 1000000);
});

for (const replacement of [true, false]) {
  test('gold recovers after clearing trades before ' + (replacement ? 'replacement' : 'an unrelated deletion'), () => {
    const { sync, post, sheet } = setup();
    const [buy] = goldBook().trades;
    const gold = { trades: [buy], deletedIDs: [], sjc: 1.2345, ring: 0, cost: 14814000, realised: 0 };
    const empty = { trades: [], deletedIDs: ['buy'], sjc: 0, ring: 0, cost: 0, realised: 0 };
    sync({ gold });
    const tab = sheet('Vàng');
    interceptOnce(tab, 'clearContent', (r, c) => r === 2 && c === 1, () => { throw Error('interrupted'); });
    const next = { ...gold, trades: [{ ...buy, id: 'new' }], deletedIDs: ['buy'] };
    assert.equal(post({ gold: replacement ? next : empty }).code, 'write');
    assert.equal(tab.rows[1][0], '');
    assert.equal(tab.rows[3][11], 14814000);
    if (!replacement) sync({ gold: { ...empty, deletedIDs: ['unrelated'] } });
    sync({ gold: { ...empty, deletedIDs: replacement ? ['buy', 'new'] : ['buy'] } });
    assert.deepEqual(tab.rows.slice(1, 7).map(row => row[11]), [0, 0, 0, '', 0, '']);
  });
}

test('a changed receipt blocks clearing the managed cells of its row', () => {
  const { sync, post, sheet } = setup();
  sync({ notices: [notice('a')] });
  const tab = sheet('Giao dịch');
  tab.rows[1][9] = 'original';
  interceptOnce(tab, 'getValues', (r, c) => r === 2 && c === 10, () => { tab.rows[1][9] = 'replacement'; });
  assert.equal(post({ deletedIDs: ['a'] }).code, 'busy');
  assert.equal(tab.rows[1][0], 'a');
  assert.equal(tab.rows[1][9], 'replacement');
});

test('a sorted row with a receipt cannot be cleared under a stale ID', () => {
  const { sync, post, sheet } = setup();
  sync({ notices: [notice('a'), notice('b')] });
  const tab = sheet('Giao dịch');
  tab.rows[1][9] = tab.rows[2][9] = 'receipt';
  interceptOnce(tab, 'isBlank', (r, c) => r === 2 && c === 10, () => {
    [tab.rows[1], tab.rows[2]] = [tab.rows[2], tab.rows[1]];
  });
  assert.equal(post({ deletedIDs: ['a'] }).code, 'busy');
  assert.equal(tab.rows[1][0], 'b');
  assert.equal(tab.rows[2][0], 'a');
});

test('refunds offset spending within each local period, keeping purchases by category', () => {
  const { sync, sheet } = setup(Date.parse('2026-02-10'));
  const feb = Date.parse('2026-01-31T17:00:00Z');
  const row = (id, amount, fields) => notice(id, amount, { bank: 'Nhập tay', time: feb, ...fields });
  sync({ timeZone: 'Asia/Ho_Chi_Minh', notices: [
    row('jan', 100, { direction: 'outgoing', time: feb - 1000 }),
    row('pay', 200, { category: 'Lương' }),
    row('meal', 40, { direction: 'outgoing', category: 'Ăn uống' }),
    row('other', 10, { direction: 'outgoing' }),
    row('refund', 30, { category: 'Hoàn tiền' }),
    row('card', 40, { category: 'Hoàn tiền' }),
    row('repeat', 80, { category: 'Hoàn tiền', status: 'Có thể trùng' }),
    row('move', 90, { category: 'Thu nợ', status: 'Thu nợ' })
  ] });
  const report = sheet('Báo cáo');
  assert.deepEqual(report.rows[1].slice(0, 4), ['02/2026', 220, 0, 220]);
  assert.deepEqual(report.rows[2].slice(0, 4), ['01/2026', 0, 100, -100]);
  assert.deepEqual(report.rows[1].slice(5, 9), ['Q1/2026', 200, 80, 120]);
  assert.deepEqual(report.rows[1].slice(10, 14), ['2026', 200, 80, 120]);
  assert.deepEqual(report.getRange(13, 17, 1, 2).getValues(), [[220, 0]]);
  assert.deepEqual(report.getRange(2, 20, 2, 2).getValues(), [['Ăn uống', 40], ['Chưa phân loại', 10]]);
});

test('moves between cards use the existing status and category and never change reports', () => {
  const { sync, sheet } = setup(Date.parse('2026-01-10'));
  const status = 'Chuyển giữa các thẻ';
  sync({ notices: [
    notice('out', 100, { direction: 'outgoing', status, category: status }),
    notice('in', 200, { direction: 'incoming', status, category: status }),
    notice('book', 15, { direction: 'outgoing', category: 'Sách' })
  ] });
  assert.deepEqual(sheet('Giao dịch').getRange(2, 8, 2, 2).getValues(), [[status, status], [status, status]]);
  const report = sheet('Báo cáo');
  for (const column of [2, 7, 12]) assert.deepEqual(report.getRange(2, column, 1, 3).getValues(), [[0, 15, -15]]);
  for (const column of [20, 24]) assert.deepEqual(report.getRange(2, column, 2, 2).getValues(), [['Sách', 15], ['', '']]);
});

test('all transfers stay in the ledger and out of every report', () => {
  const { sync, sheet } = setup(Date.parse('2026-01-10'));
  const moves = ['Trả nợ', 'Cho vay', 'Thu nợ', 'Vay thêm'].map((status, i) =>
    notice('move' + i, 100, { status, category: status, direction: i < 2 ? 'outgoing' : 'incoming' }));
  sync({ notices: [...moves, notice('purchase', 15, { direction: 'outgoing', category: 'Sách' })] });
  assert.equal(sheet('Giao dịch').getLastRow(), 6);
  const report = sheet('Báo cáo');
  for (const column of [2, 7, 12]) assert.deepEqual(report.getRange(2, column, 1, 3).getValues(), [[0, 15, -15]]);
  for (const column of [20, 24]) assert.deepEqual(report.getRange(2, column, 2, 2).getValues(), [['Sách', 15], ['', '']]);
  assert.deepEqual(report.getRange(13, 17, 1, 2).getValues(), [[0, 15]]);
});

test('credit snapshot owns A:G only, preserves omitted snapshots and clears the last deletion', () => {
  const { sync, sheet, book } = setup();
  const name = 'Tín dụng';
  sync({ credits: [] });
  assert.equal(sheet(name), undefined);
  const original = book.insertSheet(name);
  const card = { name: '=1+1', kind: 'card', owed: -10, limit: 100, toPay: 0, due: 0, updated: 1000 };
  const loan = { name: 'Xe', kind: 'loan', owed: 90, updated: 1000 };
  sync({ credits: [card, loan, { ...loan, name: 'Minh', kind: 'lent' }] });
  const tab = sheet(name + ' (app)');
  assert.equal(original.getLastRow(), 0);
  assert.deepEqual(tab.rows[0], ['Tên', 'Loại', 'Còn lại', 'Hạn mức', 'Cần trả kỳ này', 'Hạn trả', 'Cập nhật']);
  assert.deepEqual(tab.rows[1], ["'=1+1", 'Thẻ tín dụng, ví trả sau', -10, 100, 0, new Date('1970-01-01T00:00:00+07:00'), new Date(1000)]);
  assert.deepEqual(tab.rows[2], ['Xe', 'Khoản vay, trả góp', 90, '', '', '', new Date(1000)]);
  assert.equal(tab.rows[3][1], 'Cho vay');
  tab.name = 'Đổi tên';
  tab.rows[3][7] = 'Ghi chú';
  sync();
  assert.equal(tab.rows[1][2], -10);
  sync({ credits: [loan] });
  assert.equal(tab.rows[1][2], 90);
  assert.equal(tab.rows[2][0], '');
  sync({ credits: [] });
  assert.ok(tab.getRange(2, 1, 3, 7).isBlank());
  assert.equal(tab.rows[3][7], 'Ghi chú');
});

test('credit dates stay on the phone day across zones and a snapshot grows beyond the tab capacity', () => {
  const { sync, sheet } = setup();
  const due = Date.parse('2026-03-01T00:00:00+09:00');
  const credits = Array.from({ length: 24 }, (_, i) => ({ name: 'Xe ' + i, kind: 'loan', owed: 10, due, updated: due }));
  sync({ credits, timeZone: 'Asia/Tokyo' });
  const tab = sheet('Tín dụng');
  assert.deepEqual(tab.rows[24].slice(5), [new Date('2026-03-01T00:00:00+07:00'), new Date(due)]);
  assert.deepEqual(tab.formats[24].slice(2), ['#,##0', '#,##0', '#,##0', 'dd/MM/yyyy', 'dd/MM/yyyy HH:mm:ss']);
});

test('bad credit data or a changed layout blocks all writes', () => {
  const { post, sync, sheet } = setup();
  const row = { name: 'Minh', kind: 'lent', owed: 100, updated: 0 };
  for (const credits of [null, {}, [null], ...[{ name: ' ' }, { kind: 'other' }, { owed: '1' },
    { due: 1e18 }, { limit: -1 }, { updated: null }, { toPay: -1 }].map(change => [{ ...row, ...change }])]) {
    assert.equal(post({ credits }).code, 'data');
  }
  assert.equal(sheet('Giao dịch'), undefined);
  sync({ credits: [row] });
  const tab = sheet('Tín dụng');
  tab.rows[0][4] = 'Sửa';
  assert.equal(post({ credits: [], notices: [notice('x')] }).code, 'creditLayout');
  assert.equal(sheet('Giao dịch').getLastRow(), 1);
  assert.equal(tab.rows[1][0], 'Minh');
});

function part(id, bytes = 63, index = 0, chunk = index ? 'YWJj' : 'a'.repeat(84)) {
  return { action: 'save', id, bytes, appVersion: '1.4', index, chunk };
}

test('backup parts stay hidden until complete and sync leaves the owned tab alone', () => {
  const { book, post, sheet, sync } = setup();
  const personal = book.insertSheet('Sao lưu');
  const first = part(randomUUID(), 33753, 0, '+'.repeat(45000));
  assert.equal(post({ ...first, token: 'wrong' }).code, 'token');
  assert.equal(post({ action: 'unknown' }).code, 'data');
  assert.equal(post({ ...first, chunk: first.chunk + 'a' }).code, 'data');
  assert.equal(post(first).ok, true);
  const tab = sheet('Sao lưu (app)');
  assert.ok(tab.isHidden);
  const list = () => post({ action: 'list' }).copies;
  const read = index => post({ action: 'read', id: first.id, index });
  assert.deepEqual(list(), []);
  assert.equal(read(0).ok, false);
  assert.equal(post(part(first.id, first.bytes, 1)).ok, true);
  assert.deepEqual(list().map(c => [c.id, c.bytes, c.appVersion]), [[first.id, 33753, '1.4']]);
  assert.equal(read(0).chunk, first.chunk);
  assert.equal(read(1).chunk, 'YWJj');
  assert.equal(read(2).code, 'data');
  assert.equal(post({ action: 'read', token: 'wrong', id: first.id, index: 1 }).code, 'token');
  const before = JSON.stringify(tab.rows);
  tab.name = 'Renamed';
  sync({ notices: [notice('x')] });
  assert.equal(JSON.stringify(tab.rows), before);
  assert.equal(read(1).chunk, 'YWJj');
  assert.deepEqual(personal.rows, []);
});

test('backup retention protects active uploads and keeps seven newest', () => {
  const { post, sheet } = setup();
  const ids = Array.from({ length: 9 }, () => randomUUID());
  for (const id of ids.slice(0, 8)) assert.ok(post(part(id)).ok);
  const abandoned = part(randomUUID(), 33753, 0, 'a'.repeat(45000));
  assert.ok(post(abandoned).ok);
  const list = () => post({ action: 'list' }).copies.map(c => c.id);
  assert.deepEqual(list(), ids.slice(1, 8).reverse());
  assert.equal(post(part(ids[8], 3, 1)).code, 'data');
  assert.ok(post(part(ids[8])).ok);
  assert.deepEqual(list(), ids.slice(2).reverse());
  assert.equal(sheet('Sao lưu').rows.length, 9);
  assert.ok(post(part(abandoned.id, abandoned.bytes, 1)).ok);
  assert.equal(post({ action: 'read', id: ids[1], index: 0 }).ok, false);
  assert.equal(post({ action: 'list', token: 'wrong' }).code, 'token');
});

test('backup uses the sync lock, validates metadata and never trims on a failed write', () => {
  const { app, post, sheet } = setup();
  const first = part(randomUUID());
  const lock = app.LockService.getScriptLock();
  assert.ok(lock.tryLock());
  try {
    const contents = JSON.stringify(first);
    const response = app.doPost({ postData: { contents } });
    assert.equal(JSON.parse(response.text).code, 'busy');
  } finally { lock.releaseLock(); }
  for (const changed of [{ bytes: 2 ** 31 }, { bytes: -1 }, { id: '=bad' }, { appVersion: '=X' },
                         { index: -1 }, { chunk: '=123' }, { chunk: 'ab==' }]) {
    assert.equal(post({ ...first, ...changed }).code, 'data');
  }
  assert.equal(sheet('Sao lưu'), undefined);
  assert.ok(post(first).ok);
  const tab = sheet('Sao lưu');
  const before = JSON.stringify(tab.rows);
  tab.capacity = 2;
  tab.insertRowsAfter = () => { throw new Error('capacity'); };
  assert.equal(post(part(randomUUID())).code, 'full');
  assert.equal(JSON.stringify(tab.rows), before);
  assert.deepEqual(post({ action: 'list' }).copies.map(copy => copy.id), [first.id]);
});

test('read-only connection lists valid copies without touching the workbook', () => {
  const { post, sheets } = setup();
  const before = JSON.stringify(sheets);
  assert.deepEqual(post({ action: 'list' }), {
    ok: true, version: 4, spreadsheetName: 'Sổ của tôi', copies: [], hasBackups: false, hasData: false
  });
  assert.equal(JSON.stringify(sheets), before);
  assert.equal(post(part(randomUUID(), 61, 0, 'a'.repeat(82) + '==')).code, 'data');
  assert.ok(post(part(randomUUID(), 62, 0, 'a'.repeat(83) + '=')).ok);
  assert.equal(post({ action: 'list' }).hasBackups, true);
});

for (const [name, data] of [
  ['Giao dịch', { notices: [notice('one')] }],
  ['Tài sản', { assets: [{ name: 'Ví', amount: 20, percent: 100, updated: 0 }] }],
  ['Tín dụng', { credits: [{ kind: 'loan', name: 'Xe', owed: 100, updated: 0 }] }],
  ['Vàng', { gold: goldBook() }]
]) {
  test('list detects ' + name + ' data without backups and ignores headers', () => {
    const { sync, post, sheet, sheets } = setup();
    sync(data);
    const tab = sheet(name);
    tab.name = 'Renamed';
    const before = JSON.stringify(sheets);
    const result = post({ action: 'list' });
    assert.equal(result.hasBackups, false);
    assert.equal(result.hasData, true);
    assert.equal(JSON.stringify(sheets), before);
    tab.rows.length = 1;
    assert.equal(post({ action: 'list' }).hasData, false);
  });
}

test('list ignores empty trade rows beside the gold summary', () => {
  const { sync, post, sheet } = setup();
  sync({ gold: goldBook() });
  sheet('Vàng').getRange(2, 1, 2, 9).clearContent();
  assert.equal(post({ action: 'list' }).hasData, false);
});

test('bad parts and malformed metadata never displace usable backups', () => {
  const { post, sheet } = setup();
  const ids = Array.from({ length: 7 }, () => randomUUID());
  for (const id of ids) assert.ok(post(part(id)).ok);
  const rows = sheet('Sao lưu').rows;
  const damaged = rows.at(-1);
  damaged[5] = '';
  const bad = randomUUID();
  for (const [column, value] of [[0, '-'.repeat(36)], [1, -1], [1, 1e14], [2, 61], [3, 'bad'],
    [4, 2], [5, 'a'.repeat(80)], [5, '@'.repeat(84)], [5, 'a'.repeat(83) + '=']]) {
    const row = [...damaged];
    row[0] = randomUUID();
    row[5] = 'a'.repeat(84);
    row[column] = value;
    rows.push(row);
  }
  rows.push([bad, Date.now(), 33753, '1.4', 0, 'a'.repeat(45000)]);
  rows.push([bad, Date.now(), 33753, '1.4', 1, 'aaaaaaa=']);
  rows.at(-1)[1] = rows.at(-2)[1];
  assert.deepEqual(post({ action: 'list' }).copies.map(c => c.id), ids.slice(0, 6).reverse());
  assert.equal(post({ action: 'read', id: bad, index: 1 }).code, 'data');
  const newest = randomUUID();
  assert.ok(post(part(newest)).ok);
  assert.deepEqual(post({ action: 'list' }).copies.map(c => c.id), [newest, ...ids.slice(0, 6).reverse()]);
});

test('reclaim stale unfinished uploads before a new first part, preserving complete and active rows', () => {
  const { post, sheet } = setup();
  const complete = part(randomUUID());
  const start = () => part(randomUUID(), 33753, 0, 'a'.repeat(45000));
  const stale = start(), active = start();
  for (const row of [complete, stale, active]) assert.ok(post(row).ok);
  const tab = sheet('Sao lưu');
  tab.rows[1][1] = tab.rows[2][1] = Date.now() - 48 * 3600000;
  const next = start();
  tab.capacity = tab.rows.length;
  tab.insertRowsAfter = function(_, count) {
    if (this.rows.some(row => row[0] === stale.id)) throw Error('full');
    this.capacity += count;
  };
  assert.ok(post(next).ok);
  assert.deepEqual(tab.rows.slice(1).map(row => row[0]), [complete.id, active.id, next.id]);
});

test('mock and script run in one global context without Node bindings', () => {
  const context = vm.createContext({});
  vm.runInContext(fs.readFileSync(__dirname + '/mock.js', 'utf8'), context);
  vm.runInContext(script, context);
  context.connectPhone();
  const token = context.PropertiesService.getScriptProperties().getProperty('token');
  const send = request => {
    const contents = JSON.stringify({ token, ...request });
    return JSON.parse(context.doPost({ postData: { contents } }).text);
  };
  assert.ok(send({ action: 'list' }).ok);
  assert.ok(send(start).ok);
  assert.equal(send(push(0, [[rowName(1), '+123']])).head, 1);
  assert.deepEqual(send(pull()).rows, [[rowName(1), 1, '+123']]);
});

const epoch = 'first';
const salt = 'AQIDBAUGBwgJCgsMDQ4PEA==';
const check = '+123';
const start = { action: 'syncStart', epoch, salt, check, replacing: null };
const info = { action: 'syncInfo' };
const pull = (after = 0) => ({ action: 'syncPull', epoch, after });
const push = (after, rows, id = randomUUID()) => ({ action: 'syncPush', epoch, after, rows, id });
const stop = { action: 'syncStop', epoch };
const rowName = i => String(i).padStart(43, '0');

test('syncInfo is read-only and reports visible data and backups independently of history', () => {
  const { post, sync, sheets, sheet } = setup();
  const before = JSON.stringify(sheets);
  assert.deepEqual(post(info), {
    version: 4, ok: true, sync: null, hasData: false, hasBackups: false, spreadsheetName: 'Sổ của tôi'
  });
  assert.ok(JSON.stringify(sheets) === before);
  assert.ok(post(part(randomUUID())).ok);
  assert.equal(post(info).hasBackups, true);
  assert.equal(post(info).hasData, false);
  sync({ notices: [notice('one')] });
  assert.equal(post(info).hasData, true);
  assert.equal(sheet('Đồng bộ'), undefined);
});

test('syncStart compares the current epoch, owns a hidden tab by ID and syncStop removes only its history', () => {
  const { post, book, sheet } = setup();
  const foreign = book.insertSheet('Đồng bộ');
  foreign.rows.push(['Giữ lại']);
  assert.equal(post({ ...start, replacing: 'other' }).code, 'stale');
  assert.equal(post(info).sync, null);
  assert.ok(post(start).ok);
  const tab = sheet('Đồng bộ (app)');
  assert.ok(tab.isHidden);
  assert.deepEqual(tab.rows[0], ['Mã phiên', epoch, salt, "'+123", 1]);
  tab.name = 'Dữ liệu riêng';
  assert.deepEqual(post(info).sync, { epoch, salt, check, format: 1, head: 0, count: 0 });
  assert.ok(post(part(randomUUID())).ok);
  for (const replacing of [null, 'wrong']) {
    assert.equal(post({ ...start, epoch: 'second', replacing }).code, 'stale');
  }
  assert.equal(post(info).sync.epoch, epoch);
  for (const request of [stop, pull(), push(0, [])]) {
    assert.equal(post({ ...request, epoch: 'wrong' }).code, 'epoch');
    assert.equal(post({ ...request, epoch: undefined }).code, 'epoch');
  }
  assert.ok(post(stop).ok);
  assert.equal(post(info).sync, null);
  for (const request of [stop, pull(), push(0, [])]) assert.equal(post(request).code, 'epoch');
  assert.deepEqual(foreign.rows, [['Giữ lại']]);
  assert.equal(post({ action: 'list' }).copies.length, 1);
});

test('invalid syncStart cannot create or replace history', () => {
  const { post, sheet } = setup();
  for (const change of [{ epoch: '' }, { epoch: 1 }, { salt: '' }, { salt: 'invalid' },
      { check: null }, { check: '' }, { check: '=bad' }, { replacing: undefined }]) {
    assert.equal(post({ ...start, ...change }).code, 'data');
    assert.equal(sheet('Đồng bộ'), undefined);
  }
  assert.ok(post(start).ok);
  assert.equal(post({ ...start, replacing: epoch }).code, 'data');
  assert.equal(post({ ...start, epoch: 'next', replacing: epoch, salt: null }).code, 'data');
  assert.equal(post(info).sync.epoch, epoch);
});

test('push replaces in place, keeps text literal and pulls in sequence order after a sort', () => {
  const { post, sheet } = setup();
  assert.ok(post(start).ok);
  const tab = sheet('Đồng bộ');
  tab.name = 'Lịch sử';
  const a = rowName(1), b = '-' + 'b'.repeat(42), c = rowName(3), d = rowName(4);
  assert.deepEqual(post(pull()), { version: 4, ok: true, head: 0, more: false, rows: [], landed: false });
  assert.deepEqual(post(push(0, [[a, '0001'], [b, '+002'], [c, '1/12']])),
    { version: 4, ok: true, head: 3 });
  for (const i of [1, 2, 3]) {
    assert.equal(tab.formats[i][0], '@');
    assert.equal(tab.formats[i][2], '@');
    assert.equal(typeof tab.rows[i][1], 'number');
  }
  assert.ok(tab.rows[2][0].startsWith("'-"));
  assert.ok(tab.rows[2][2].startsWith("'+"));
  [tab.rows[2], tab.rows[3]] = [tab.rows[3], tab.rows[2]];
  assert.deepEqual(post(pull(1)).rows, [[b, 2, '+002'], [c, 3, '1/12']]);
  assert.equal(post(push(3, [[d, '1e10'], [c, '=1+1'], [a, ' @x']])).head, 6);
  assert.deepEqual(tab.rows.slice(1).map(line => line[1]), [6, 5, 2, 4]);
  assert.equal(tab.rows[2][2], "'=1+1");
  assert.equal(tab.rows[1][2], "' @x");
  tab.rows[3][0] = b;
  tab.rows[3][2] = '+002';
  assert.deepEqual(post(pull(2)), { version: 4, ok: true, head: 6, more: false,
    rows: [[d, 4, '1e10'], [c, 5, '=1+1'], [a, 6, ' @x']], landed: false });
  assert.deepEqual(post(pull(6)).rows, []);
  assert.deepEqual(post(info).sync, { epoch, salt, check, format: 1, head: 6, count: 4 });
  assert.equal(post({ ...start, epoch: 'second', replacing: 'wrong' }).code, 'stale');
  assert.equal(post(info).sync.count, 4);
  assert.ok(post({ ...start, epoch: 'second', replacing: epoch }).ok);
  assert.equal(tab.getLastRow(), 1);
  assert.equal(post(pull()).code, 'epoch');
  assert.deepEqual(post(info).sync, { epoch: 'second', salt, check, format: 1, head: 0, count: 0 });
});

test('push checks the entire batch and current head before writing', () => {
  const { post, sheet } = setup();
  assert.ok(post(start).ok);
  const a = rowName(1), b = rowName(2);
  assert.ok(post(push(0, [[a, 'one']])).ok);
  const tab = sheet('Đồng bộ');
  const before = JSON.stringify(tab);
  for (const after of [-1, 1.5, '1', null, 2 ** 53]) {
    assert.equal(post(pull(after)).code, 'data');
    assert.equal(post(push(after, [[a, 'two']])).code, 'data');
  }
  for (const after of [0, 2]) assert.equal(post(push(after, [[b, 'two']])).code, 'stale');
  for (const row of [[a, 'dup'], null, {}, [], [b], [b, 'x', 'y'], [null, 'x'], ['bad', 'x'],
      [b + 'x', 'x'], ['=' + b.slice(1), 'x'], [b, 1], [b, ''], [b, 'a'.repeat(45001)]]) {
    assert.equal(post(push(1, [[a, 'two'], row])).code, 'data');
  }
  assert.equal(post(push(1, null)).code, 'data');
  assert.equal(post(push(1, Array.from({ length: 1001 }, (_, i) => [rowName(i), 'x']))).code, 'data');
  assert.ok(JSON.stringify(tab) === before);
});

test('body limits apply per row and to each page, including exactly 700000 characters', () => {
  const { post } = setup();
  assert.ok(post(start).ok);
  const full = Array.from({ length: 15 }, (_, i) => [rowName(i), 'a'.repeat(45000)]);
  const batch = [...full, [rowName(15), 'b'.repeat(25000)]];
  assert.equal(post(push(0, [...batch, [rowName(16), 'c']])).code, 'data');
  assert.equal(post(push(0, batch)).head, 16);
  assert.equal(post(push(16, [[rowName(16), 'c']])).head, 17);
  const first = post(pull());
  assert.equal(first.head, 17);
  assert.equal(first.more, true);
  assert.equal(first.rows.length, 16);
  assert.equal(first.rows.at(-1)[1], 16);
  assert.deepEqual(post(pull(16)), { version: 4, ok: true, head: 17, more: false, rows: [[rowName(16), 17, 'c']], landed: false });
});

test('visible writes require the active epoch and exact cursor before creating or changing any tab', () => {
  const { post, sheet, sync, sheets, app } = setup();
  const visible = { notices: [notice('new')], credits: [], gold: goldBook(),
    assets: [{ name: 'Ví', amount: 10, percent: 100, updated: 0 }] };
  const guard = { epoch, cursor: 1 };
  const unchanged = (changes, code) => {
    const before = JSON.stringify(sheets);
    assert.equal(post({ ...visible, ...changes }).code, code);
    assert.ok(JSON.stringify(sheets) === before);
  };
  unchanged({ sync: guard }, 'epoch');
  assert.ok(post(start).ok);
  assert.ok(post(push(0, [[rowName(1), 'one']])).ok);
  for (let i = 0; i < 2; i++) {
    unchanged({}, 'syncOn');
    unchanged({ sync: null }, 'syncOn');
    unchanged({ sync: { ...guard, epoch: 'other' } }, 'syncOn');
    for (const cursor of [undefined, 0, 2, '1']) unchanged({ sync: { epoch, cursor } }, 'stale');
    sync({ ...visible, sync: guard });
    assert.equal(sheet('Giao dịch').rows[1][0], 'new');
    app.connectPhone();
  }
  assert.ok(post(stop).ok);
  unchanged({ sync: guard }, 'epoch');
  sync({ notices: [notice('other')] });
  assert.equal(sheet('Giao dịch').rows[2][0], 'other');
});

test('damaged history blocks reads, writes, replacement and stop but leaves backup access intact', () => {
  const { post, sheet, sheets } = setup();
  const a = rowName(1), b = rowName(2);
  assert.ok(post(start).ok);
  assert.ok(post(push(0, [[a, 'one'], [b, 'two']])).ok);
  const tab = sheet('Đồng bộ');
  const original = structuredClone(tab.rows);
  for (const [r, c, value] of [[0, 0, 'bad'], [0, 1, ''], [0, 2, 123], [0, 3, ''], [0, 4, 2],
      [1, 0, 'bad'], [1, 0, b], [1, 1, 0], [1, 1, 2], [1, 1, 1.5], [1, 1, '1'],
      [1, 2, 123], [1, 2, ''], [1, 2, '=A1'], [1, 3, 'extra'], [0, 5, 'extra']]) {
    tab.rows = structuredClone(original);
    tab.rows[r][c] = value;
    const before = JSON.stringify(sheets);
    for (const request of [info, pull(), push(2, [[a, 'change']]), { ...start, epoch: 'next', replacing: epoch },
        stop, { sync: { epoch, cursor: 2 } }]) {
      assert.equal(post(request).code, 'syncLayout');
    }
    assert.ok(JSON.stringify(sheets) === before);
    assert.ok(post({ action: 'list' }).ok);
  }
  tab.clearContents();
  assert.equal(post(info).code, 'syncLayout');
});

test('a partial push leaves a recoverable head even when physical and sequence order differ', () => {
  const { app, post, sheet } = setup();
  const a = rowName(1), b = rowName(2), c = rowName(3);
  assert.ok(post(start).ok);
  assert.equal(post(push(0, [[a, 'one'], [b, 'two'], [c, 'three']])).head, 3);
  const tab = sheet('Đồng bộ');
  interceptOnce(tab, 'setValues', row => row === 2, () => { throw Error('interrupted'); });
  let flushed = false;
  app.SpreadsheetApp.flush = () => { flushed = true; };
  const batch = [[c, 'new three'], [a, 'new one']];
  assert.equal(post(push(3, batch)).code, 'write');
  assert.ok(flushed);
  assert.equal(post(push(3, batch)).code, 'stale');
  assert.deepEqual(post(pull(3)), { version: 4, ok: true, head: 5, rows: [[a, 5, 'new one']], more: false, landed: false });
  assert.equal(post(info).sync.head, 5);
  assert.equal(post(push(5, [batch[0]])).head, 6);
  assert.deepEqual(post(pull()).rows, [[b, 2, 'two'], [a, 5, 'new one'], [c, 6, 'new three']]);
});

test('push stops if a user moves a row while its cells are formatted', () => {
  const { post, sheet } = setup();
  assert.ok(post(start).ok);
  const a = rowName(1), b = rowName(2);
  assert.equal(post(push(0, [[a, 'one'], [b, 'two']])).head, 2);
  const tab = sheet('Đồng bộ');
  interceptOnce(tab, 'setNumberFormat', row => row === 2, () => {
    [tab.rows[1], tab.rows[2]] = [tab.rows[2], tab.rows[1]];
  });
  assert.equal(post(push(2, [[a, 'new']])).code, 'busy');
  assert.deepEqual(post(pull()).rows, [[a, 1, 'one'], [b, 2, 'two']]);
});

test('pulling 5000 rows and pushing 1000 use a few ranges each', () => {
  const { post, sheet } = setup();
  assert.ok(post(start).ok);
  const tab = sheet('Đồng bộ');
  for (let n = 0; n < 5000; n += 1000) {
    const batch = Array.from({ length: 1000 }, (_, i) => [rowName(n + i), '0001']);
    tab.rangeCalls = 0;
    assert.equal(post(push(n, batch)).head, n + 1000);
    assert.ok(tab.rangeCalls <= 8);
  }
  tab.rangeCalls = 0;
  const page = post(pull());
  assert.equal(page.rows.length, 5000);
  assert.equal(page.more, false);
  assert.ok(tab.rangeCalls <= 3);
  const changes = Array.from({ length: 1000 }, (_, i) => [rowName(5 * i), '+111']);
  tab.rangeCalls = 0;
  assert.equal(post(push(5000, changes)).head, 6000);
  assert.ok(tab.rangeCalls <= 12, String(tab.rangeCalls));
  const updated = post(pull());
  assert.equal(updated.rows.length, 5000);
  assert.deepEqual(updated.rows[0], [rowName(1), 2, '0001']);
  assert.deepEqual(updated.rows.at(-1), [rowName(4995), 6000, '+111']);
});

test('a pull tells whether an upload without a reply landed, also after another device replaced its rows', () => {
  const { post } = setup();
  assert.ok(post(start).ok);
  const id = randomUUID(), refused = randomUUID();
  assert.ok(post(push(0, [[rowName(1), '0001']], id)).ok);
  assert.equal(post(push(0, [[rowName(1), '0003']], refused)).code, 'stale');
  assert.ok(post(push(1, [[rowName(1), '0002']])).ok);
  const page = post({ ...pull(), sent: id });
  assert.equal(page.landed, true);
  assert.deepEqual(page.rows, [[rowName(1), 2, '0002']]);
  assert.equal(post({ ...pull(), sent: refused }).landed, false);
  assert.equal(post(pull()).landed, false);
  assert.equal(post({ ...push(2, []), id: 'x' }).code, 'data');
  assert.ok(post({ ...start, epoch: 'second', replacing: epoch }).ok);
  assert.equal(post({ ...pull(), epoch: 'second', sent: id }).landed, false);
});

test('a pull with nothing new does not read the bodies', () => {
  const { post, sheet } = setup();
  assert.ok(post(start).ok);
  assert.deepEqual(post(pull()), { version: 4, ok: true, head: 0, more: false, rows: [], landed: false });
  assert.equal(post(push(0, [[rowName(1), '0001'], [rowName(2), '0002']])).head, 2);
  const tab = sheet('Đồng bộ');
  const getRange = tab.getRange;
  tab.getRange = function (row, column, height = 1, width = 1) {
    assert.ok(row === 1 || column + width - 1 < 3, 'read a body');
    return getRange.call(this, row, column, height, width);
  };
  assert.deepEqual(post(pull(2)), { version: 4, ok: true, head: 2, more: false, rows: [], landed: false });
  tab.getRange = getRange;
  assert.equal(post({ ...pull(2), epoch: 'other' }).code, 'epoch');
  assert.equal(post(pull(1)).rows.length, 1);
  assert.deepEqual(post(pull(3)).head, 2);
});

test('a change to the epoch or an intervening cell during a scattered push stops the write', () => {
  for (const [row, column] of [[0, 1], [2, 2]]) {
    const { post, sheet } = setup();
    assert.ok(post(start).ok);
    const batch = Array.from({ length: 5 }, (_, i) => [rowName(i), 'old']);
    assert.equal(post(push(0, batch)).head, 5);
    const tab = sheet('Đồng bộ');
    const writes = tab.writes.length;
    interceptOnce(tab, 'setNumberFormat', r => r === 2, () => { tab.rows[row][column] = 'edited'; });
    assert.equal(post(push(5, [0, 2, 4].map(i => [rowName(i), 'new']))).code, 'busy');
    assert.equal(tab.writes.length, writes);
    assert.equal(tab.rows[row][column], 'edited');
  }
});

test('sync actions share the token and lock and cannot change the workbook on refusal', () => {
  const { app, post, sheets } = setup();
  assert.ok(post(start).ok);
  const before = JSON.stringify(sheets);
  for (const request of [info, { ...start, epoch: 'second', replacing: epoch }, pull(), push(0, [[rowName(1), 'one']]), stop]) {
    assert.equal(post({ ...request, token: 'wrong' }).code, 'token');
    const lock = app.LockService.getScriptLock();
    assert.ok(lock.tryLock());
    try {
      const result = JSON.parse(app.doPost({ postData: { contents: JSON.stringify(request) } }).text);
      assert.equal(result.code, 'busy');
      assert.equal(result.version, 4);
    } finally { lock.releaseLock(); }
  }
  assert.ok(JSON.stringify(sheets) === before);
});
