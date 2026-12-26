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
  const upload = push(0, ['+123']);
  assert.equal(send(upload).head, 1);
  assert.deepEqual(send(pull()).rows, [[1, upload.id, '+123']]);
});

const epoch = 'first';
const salt = 'AQIDBAUGBwgJCgsMDQ4PEA==';
const check = '+123';
const info = { action: 'syncInfo' };
const pull = (after = 0) => ({ action: 'syncPull', epoch, after });
const push = (after, rows, changes = {}) => ({
  action: 'syncPush', epoch, after, id: randomUUID(), offset: 0, done: true, rows, ...changes
});
const begin = (rows = [], next = epoch, replacing = null) =>
  push(0, rows, { epoch: next, start: { epoch: next, salt, check, replacing } });
const start = begin();
const stop = { action: 'syncStop', epoch };

test('a start is invisible until its last call commits the entire journal', () => {
  const { post, sheet } = setup();
  const upload = begin(['+123', '0000']);
  assert.deepEqual(post({ ...upload, done: false }), { version: 4, ok: true, head: 0 });
  assert.equal(post(info).sync, null);
  assert.equal(post(pull()).code, 'epoch');
  assert.equal(post({ ...upload, offset: 2, rows: ['YQ=='] }).head, 3);
  assert.deepEqual(post(info).sync, { epoch, salt, check, format: 1, head: 3 });
  assert.deepEqual(post(pull(1)), { version: 4, ok: true, head: 3, more: false,
    rows: [[2, upload.id, '0000'], [3, upload.id, 'YQ==']] });
  const tab = sheet('Đồng bộ');
  assert.ok(tab.isHidden && tab.warningOnly);
  assert.deepEqual(tab.writes.filter(([row]) => row === 1), [[1, 1, 1, 7]]);
  assert.deepEqual(tab.rows[0], ['Mã phiên', epoch, salt, "'+123", 1, 2, 3]);
});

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
  assert.ok(post(push(0, ['b25l'])).ok);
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

test('sync actions share the token and lock and cannot change the workbook on refusal', () => {
  const { app, post, sheets } = setup();
  assert.ok(post(start).ok);
  const before = JSON.stringify(sheets);
  for (const request of [info, begin([], 'second', epoch), pull(), push(0, ['b25l']), stop]) {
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

test('start and stop own the hidden tab by ID and leave other tabs and backups alone', () => {
  const { post, book, sheet, app } = setup();
  const foreign = book.insertSheet('Đồng bộ');
  foreign.rows.push(['Giữ lại']);
  assert.equal(post(begin([], 'next', 'missing')).code, 'stale');
  assert.equal(post(start).head, 0);
  const tab = sheet('Đồng bộ (app)');
  tab.name = 'Dữ liệu riêng';
  assert.deepEqual(post(info).sync, { epoch, salt, check, format: 1, head: 0 });
  assert.ok(post(part(randomUUID())).ok);
  for (const replacing of [null, 'wrong']) assert.equal(post(begin([], 'next', replacing)).code, 'stale');
  for (const request of [stop, pull(), push(0, ['YQ=='])]) {
    assert.equal(post({ ...request, epoch: 'wrong' }).code, 'epoch');
    assert.equal(post({ ...request, epoch: undefined }).code, 'epoch');
  }
  assert.ok(post(stop).ok);
  assert.equal(post(info).sync, null);
  for (const request of [stop, pull(), push(0, [])]) assert.equal(post(request).code, 'epoch');
  assert.deepEqual(foreign.rows, [['Giữ lại']]);
  assert.equal(post({ action: 'list' }).copies.length, 1);
  assert.equal(app.PropertiesService.getScriptProperties().getProperty('sheet:Đồng bộ'), null);
});

test('invalid starts, offsets, UUIDs, sizes and noncanonical base64 never stage rows', () => {
  const { post, sheet } = setup();
  for (const change of [{ epoch: '' }, { epoch: 1 }, { salt: '' }, { salt: 'invalid' },
      { check: null }, { check: '' }, { check: '=bad' }, { replacing: undefined }]) {
    assert.equal(post({ ...start, start: { ...start.start, ...change } }).code, 'data');
  }
  const page = [...Array(15).fill('a'.repeat(45000)), 'b'.repeat(25000)];
  const invalid = [[], ['', 'YQ=='], [null], [1234], [['YQ==']], ['===='], ['YQ='], ['a b/'],
    ['AB=='], ['AAB='], ['abcd\n'], ['a'.repeat(45004)], [...page, 'YQ=='], Array(1001).fill('YQ==')];
  for (const rows of invalid.slice(1)) assert.equal(post(begin(rows)).code, 'data');
  for (const change of [{ after: 1 }, { epoch: 'other' }, { start: null }, { done: 1 }, { done: undefined },
      { offset: -1 }, { offset: 0.5 }, { id: 'x'.repeat(36) }, { id: 1 }, { rows: null }]) {
    assert.equal(post({ ...start, ...change }).code, 'data');
  }
  assert.equal(sheet('Đồng bộ'), undefined);
  assert.equal(post(begin(page)).head, 16);
  const tab = sheet('Đồng bộ'), count = tab.writes.length;
  assert.equal(post(begin([], epoch, epoch)).code, 'data');
  for (const rows of invalid) assert.equal(post(push(16, rows)).code, 'data');
  for (const after of [-1, 1.1, '1', null]) assert.equal(post(pull(after)).code, 'data');
  assert.equal(post(pull(17)).code, 'syncLayout');
  assert.equal(post(push(16, ['YQ=='], { offset: 1 })).code, 'stale');
  assert.equal(post(push(16, ['YQ=='], { offset: 99984 })).code, 'syncFull');
  assert.equal(tab.writes.length, count);
  assert.equal(post(push(16, Array(1000).fill('YQ=='))).head, 1016);
  const first = post(pull());
  assert.equal(first.more, true);
  assert.equal(first.head, 1016);
  assert.deepEqual(first.rows.map(row => row[2]), page);
  assert.equal(post(pull(1)).more, false);
  assert.equal(post(pull(16)).rows.length, 1000);
});

test('the 100000th committed row fits, then replacement starts a fresh journal', () => {
  const { app, post, sheet } = setup();
  assert.ok(post(start).ok);
  const tab = sheet('Đồng bộ');
  tab.capacity = 100000;
  app.PropertiesService.getScriptProperties().setProperty('sync:epoch', JSON.stringify({ epoch, first: 2, head: 99999 }));
  tab.rows[0][6] = 99999;
  assert.equal(post(push(99999, ['AQ=='])).head, 100000);
  assert.equal(post(pull(99999)).rows[0][0], 100000);
  const count = tab.writes.length;
  assert.equal(post(push(100000, ['AQ=='])).code, 'syncFull');
  assert.equal(tab.writes.length, count);
  assert.equal(post(begin([], 'next', epoch)).head, 0);
  assert.equal(post(info).sync.epoch, 'next');
});

test('pulls read only the header and the requested tail of 5000 long bodies', () => {
  const { app, post, sheet } = setup();
  assert.ok(post(start).ok);
  const tab = sheet('Đồng bộ'), id = randomUUID(), body = 'a'.repeat(45000);
  tab.capacity = 5001;
  app.PropertiesService.getScriptProperties().setProperty('sync:epoch', JSON.stringify({ epoch, first: 2, head: 5000 }));
  tab.rows[0][6] = 5000;
  for (let seq = 1; seq <= 5000; seq++) tab.rows.push([seq, id, body]);
  tab.charactersRead = 0;
  assert.equal(post(info).sync.head, 5000);
  const header = tab.charactersRead;
  assert.ok(header > 0 && header < 100);
  tab.charactersRead = 0;
  assert.deepEqual(post(pull(5000)).rows, []);
  assert.equal(tab.charactersRead, header);
  tab.charactersRead = 0;
  assert.deepEqual(post(pull(4999)).rows, [[5000, id, body]]);
  assert.equal(tab.charactersRead, header + 4 + id.length + body.length);
  const page = post(pull());
  assert.equal(page.rows.length, 15);
  assert.equal(page.more, true);
  assert.equal(post(pull(15)).rows[0][0], 16);
});

test('numeric cells can be text, and Sheets returns escaped text without an apostrophe', () => {
  const { post, sheet } = setup();
  const upload = begin(['+123']);
  assert.ok(post(upload).ok);
  const tab = sheet('Đồng bộ');
  tab.rows[0].splice(3, 4, '+123', '1', '2', '1');
  tab.rows[1] = ['1', upload.id, '+123'];
  assert.deepEqual(post(pull()).rows, [[1, upload.id, '+123']]);
  assert.equal(post(push(1, ['0000'])).head, 2);
});

test('sorted, deleted, blank or non-text journal cells stop a pull', () => {
  const { post, sheet } = setup();
  assert.ok(post(begin(['YQ==', 'Yg=='])).ok);
  const tab = sheet('Đồng bộ'), original = structuredClone(tab.rows);
  const invalid = [rows => rows.splice(1, 1), rows => rows.pop(),
    rows => rows.splice(1, 2, rows[2], rows[1]), rows => { rows[1][0] = true; }];
  for (const column of [1, 2]) {
    for (const value of ['', ' ', 1234, null]) invalid.push(rows => { rows[1][column] = value; });
  }
  for (const edit of invalid) {
    tab.rows = structuredClone(original);
    edit(tab.rows);
    assert.equal(post(pull()).code, 'syncLayout');
  }
});

test('a staged row cannot be published by raising G1 by hand', () => {
  const { post, sheet } = setup();
  assert.ok(post(begin(['YQ=='])).ok);
  assert.ok(post(push(1, ['Yg=='], { done: false })).ok);
  assert.equal(post(pull()).rows.length, 1);
  sheet('Đồng bộ').rows[0][6] = 2;
  assert.deepEqual(post(info).sync, { epoch, damaged: true });
  for (const request of [pull(), pull(1), push(2, ['Yw==']), { sync: { epoch, cursor: 2 } }]) {
    const reply = post(request);
    assert.equal(reply.code, 'syncLayout');
    assert.equal(reply.rows, undefined);
  }
  assert.ok(post(begin([], 'repaired', epoch)).ok);
});

test('a missing or legacy watermark permits the committed header', () => {
  const { app, post } = setup();
  const props = app.PropertiesService.getScriptProperties();
  assert.ok(post(begin(['YQ=='])).ok);
  assert.equal(post(push(1, ['Yg=='])).head, 2);
  for (const mark of [null, epoch]) {
    if (mark === null) props.deleteProperty('sync:epoch');
    else props.setProperty('sync:epoch', mark);
    assert.equal(post(info).sync.head, 2);
    assert.equal(post(pull()).rows.length, 2);
  }
});

test('an interrupted commit accepts only its old and intended header positions', () => {
  const { app, book, post, sheet } = setup();
  const props = app.PropertiesService.getScriptProperties();
  const mark = () => JSON.parse(props.getProperty('sync:epoch'));
  assert.ok(post(begin(['YQ=='])).ok);
  const old = mark();
  const tab = sheet('Đồng bộ');
  const header = tab.rows[0].slice();
  function interruptFinalWrite(request) {
    book.onWrite = (when, method) => {
      if (when === 'before' && method === 'setProperty' && tab.rows[0][1] === request.epoch &&
          tab.rows[0][6] === request.after + request.rows.length) throw Error('property unavailable');
    };
    const reply = post(request);
    delete book.onWrite;
    assert.equal(reply.code, 'write');
    assert.deepEqual(mark(), { ...old, next: { epoch: request.epoch, first: tab.rows[0][5], head: tab.rows[0][6] } });
  }
  interruptFinalWrite(push(1, ['Yg==', 'Yw==']));
  const committed = tab.rows[0].slice();
  tab.rows[0][6] = 2;
  assert.equal(post(pull()).code, 'syncLayout');
  tab.rows[0] = committed;
  assert.equal(post(info).sync.head, 3);
  assert.deepEqual(mark(), { epoch, first: 2, head: 3 });
  tab.rows[0] = header.slice();
  assert.equal(post(pull()).code, 'syncLayout');
  props.setProperty('sync:epoch', JSON.stringify({ ...old, next: { epoch, first: 2, head: 3 } }));
  assert.equal(post(info).sync.head, 1);
  assert.deepEqual(mark(), old);
  interruptFinalWrite(begin(['ZA=='], 'second', epoch));
  assert.equal(post({ ...pull(), epoch: 'second' }).rows.length, 1);
  assert.ok(post(push(1, ['YQ=='], { epoch: 'second' })).ok);
});

test('an abandoned intention or a legacy watermark cannot authorize rows staged later', () => {
  for (const legacy of [false, true]) {
    const { app, book, post, sheet } = setup();
    const props = app.PropertiesService.getScriptProperties();
    assert.ok(post(begin(['YQ=='])).ok);
    if (legacy) props.setProperty('sync:epoch', epoch);
    else {
      const tab = sheet('Đồng bộ');
      props.setProperty('sync:epoch', JSON.stringify({ epoch, first: 2, head: 1, next: { epoch, first: 2, head: 3 } }));
      tab.rows.push(['2', randomUUID(), 'Yg=='], ['3', randomUUID(), 'Yw==']);
    }
    assert.ok(post(push(1, ['ZA=='], { done: false })).ok);
    sheet('Đồng bộ').rows[0][6] = legacy ? 2 : 3;
    const reply = post(pull());
    assert.equal(reply.code, 'syncLayout');
    assert.equal(reply.rows, undefined);
  }
});

test('a first history committed without its final property write is still known after its tab is lost', () => {
  const { app, book, post, sheet } = setup();
  const props = app.PropertiesService.getScriptProperties();
  assert.ok(post(begin(['YQ=='])).ok);
  props.setProperty('sync:epoch', JSON.stringify({ epoch: null, first: null, head: null,
    next: { epoch, first: 2, head: 1 } }));
  assert.equal(post(info).sync.head, 1);
  book.deleteSheet(sheet('Đồng bộ'));
  assert.deepEqual(post(info).sync, { epoch, damaged: true });
});

for (const [cell, column, value] of [['G1 lowered', 6, 1], ['F1 changed', 5, 3]]) {
  test('commit watermark catches ' + cell + ' and lets a replacement repair it', () => {
    const { post, sheet } = setup();
    assert.ok(post(begin(['YQ=='])).ok);
    assert.equal(post(push(1, ['Yg=='])).head, 2);
    sheet('Đồng bộ').rows[0][column] = value;
    assert.deepEqual(post(info).sync, { epoch, damaged: true });
    for (const request of [pull(), push(value, ['Yw==']), { sync: { epoch, cursor: value } }]) {
      assert.equal(post(request).code, 'syncLayout');
    }
    const repair = begin(['ZA=='], 'repaired', epoch);
    assert.ok(post(repair).ok);
    assert.deepEqual(post({ ...pull(), epoch: 'repaired' }).rows, [[1, repair.id, 'ZA==']]);
  });
}

for (const missing of [true, false]) {
  test((missing ? 'missing' : 'damaged') + ' journal blocks sync until replacement or stop', () => {
    const { post, sheet, book } = setup();
    assert.ok(post(begin(['YQ==', 'Yg=='])).ok);
    const tab = sheet('Đồng bộ');
    if (missing) book.deleteSheet(tab);
    else tab.rows[0][0] = '';
    assert.deepEqual(post(info).sync, { epoch, damaged: true });
    for (const request of [pull(), push(2, ['YQ==']), {}, { sync: { epoch, cursor: 2 } }]) {
      assert.equal(post(request).code, 'syncLayout');
    }
    assert.equal(sheet('Giao dịch'), undefined);
    assert.ok(post(part(randomUUID())).ok);
    assert.equal(post(begin([], 'next', 'wrong')).code, 'stale');
    const upload = begin(['Yw=='], 'next', epoch);
    assert.ok(post({ ...upload, done: false }).ok);
    assert.deepEqual(post(info).sync, { epoch, damaged: true });
    const replacement = sheet('Đồng bộ');
    if (!missing) assert.equal(replacement.rows[2][2], 'Yg==');
    assert.equal(post({ ...upload, offset: 1, rows: ['ZA=='] }).head, 2);
    assert.equal(replacement.rows[0][5], missing ? 2 : 4);
    assert.deepEqual(post({ ...pull(), epoch: 'next' }).rows, [[1, upload.id, 'Yw=='], [2, upload.id, 'ZA==']]);
    if (missing) book.deleteSheet(replacement);
    else replacement.rows[0] = [];
    assert.deepEqual(post(info).sync, { epoch: 'next', damaged: true });
    assert.equal(post(stop).code, 'epoch');
    assert.ok(post({ ...stop, epoch: 'next' }).ok);
    assert.equal(post(info).sync, null);
    assert.equal(sheet('Đồng bộ'), undefined);
    assert.equal(post({ action: 'list' }).copies.length, 1);
  });
}

const assets = [{ name: 'Ví', amount: 10, percent: 100, updated: 0 }];
const credits = [{ name: 'Xe', kind: 'loan', owed: 10, updated: 0 }];
const emptyGold = { trades: [], deletedIDs: [], sjc: 0, ring: 0, cost: 0, realised: 0 };

test('1.5 stays incremental until sync starts, then a replacement removes every obsolete managed ID', () => {
  const { post, sheet, sync } = setup();
  sync({ notices: [notice('old'), notice('old2')], gold: goldBook(), assets, credits });
  const ledger = sheet('Giao dịch'), gold = sheet('Vàng'), portfolio = sheet('Tài sản'), loans = sheet('Tín dụng');
  ledger.rows[1][9] = 'keep';
  ledger.rows.push(['', 'manual']);
  gold.rows[1][9] = 'receipt';
  gold.rows.push(['', 'manual']);
  portfolio.rows[1][4] = 'extra';
  loans.rows[1][7] = 'extra';
  sync({ notices: [notice('kept')] });
  assert.equal(ledger.rows[1][0], 'old');
  assert.equal(gold.rows[1][0], 'buy');
  assert.equal(portfolio.rows[1][0], 'Ví');
  assert.equal(loans.rows[1][0], 'Xe');
  assert.ok(post(start).ok);
  assert.equal(post({ deletedIDs: ['kept'] }).code, 'syncOn');
  assert.ok(post(begin([], 'next', epoch)).ok);
  const guard = { epoch: 'next', cursor: 0 };
  const changed = goldBook();
  changed.trades.shift();
  sync({ sync: guard, notices: [notice('kept', 20)], gold: changed,
    assets: [{ ...assets[0], name: 'Mới' }], credits: [{ ...credits[0], name: 'Mới' }] });
  assert.deepEqual(ledger.rows.slice(1).map(r => r[0]), ['', '', 'kept']);
  assert.equal(ledger.rows[1][9], 'keep');
  assert.equal(ledger.rows[2][1], 'manual');
  assert.equal(sheet('Báo cáo').rows[1][1], 20);
  assert.equal(gold.rows[1][0], '');
  assert.equal(gold.rows[1][9], 'receipt');
  assert.equal(gold.rows[2][0], 'sale');
  assert.equal(portfolio.rows[1][0], 'Mới');
  assert.equal(loans.rows[1][0], 'Mới');
  sync({ sync: guard, credits: [], gold: emptyGold });
  assert.equal(ledger.getLastRow(), 3);
  assert.equal(gold.rows[2][0], '');
  assert.equal(gold.rows.at(-1)[1], 'manual');
  assert.ok(portfolio.getRange(2, 1, 2, 4).isBlank());
  assert.ok(loans.getRange(2, 1, 1, 7).isBlank());
  assert.equal(portfolio.rows[1][4], 'extra');
  assert.equal(loans.rows[1][7], 'extra');
});

test('omitted optional snapshots in a complete state cannot leave old trades or credits', () => {
  const { sync, post, sheet } = setup();
  sync({ credits, gold: goldBook() });
  assert.ok(post(start).ok);
  sync({ sync: { epoch, cursor: 0 } });
  assert.ok(sheet('Vàng').getRange(2, 1, 2, 9).isBlank());
  assert.equal(sheet('Vàng').rows[1][11], 0);
  assert.ok(sheet('Tín dụng').getRange(2, 1, 1, 7).isBlank());
});

test('a repeated part and a lost commit reply cannot duplicate rows or hide the upload ID', () => {
  const { post, sheet } = setup();
  const first = begin(['YQ==']);
  assert.equal(post(first).head, 1);
  assert.equal(post(first).code, 'stale');
  const part = push(1, ['Yg=='], { done: false });
  for (let i = 0; i < 2; i++) assert.equal(post(part).head, 1);
  assert.deepEqual(post(pull()).rows, [[1, first.id, 'YQ==']]);
  const commit = { ...part, done: true, offset: 1, rows: ['Yw=='] };
  assert.equal(post(commit).head, 3);
  assert.equal(post(commit).code, 'stale');
  const other = push(3, ['ZA==']);
  assert.equal(post(other).head, 4);
  assert.deepEqual(post(pull(1)).rows, [[2, part.id, 'Yg=='], [3, part.id, 'Yw=='], [4, other.id, 'ZA==']]);
  assert.equal(sheet('Đồng bộ').getLastRow(), 5);
});

for (const order of ['AABB', 'ABAB', 'ABBA', 'BAAB', 'BABA', 'BBAA']) {
  test('two devices stage and commit in order ' + order, () => {
    const { post } = setup();
    assert.ok(post(start).ok);
    const calls = { A: push(0, ['YQ==', 'Yg=='], { done: false }), B: push(0, ['Yw=='], { done: false }) };
    const seen = new Set();
    let winner;
    for (const device of order) {
      const call = calls[device];
      const done = seen.has(device);
      const result = post(done ? { ...call, offset: call.rows.length, done, rows: ['ZA=='] } : call);
      if (result.ok && done) {
        assert.equal(winner, undefined);
        winner = device;
      } else if (!result.ok) assert.equal(result.code, 'stale');
      seen.add(device);
      const accepted = calls[winner];
      const rows = accepted ? [...accepted.rows, 'ZA=='].map((body, i) => [i + 1, accepted.id, body]) : [];
      assert.deepEqual(post(pull()).rows, rows);
    }
    assert.equal(winner, order === 'AABB' || order === 'BBAA' ? order[0] : order[1]);
  });
}

test('both prefix checks detect changed ownership and sequence, including edits during the last write', () => {
  for (const during of [false, true]) for (const column of [0, 1]) {
    const { post, sheet } = setup();
    assert.ok(post(start).ok);
    const part = push(0, ['YQ==', 'Yg=='], { done: false });
    assert.ok(post(part).ok);
    const tab = sheet('Đồng bộ'), count = tab.writes.length;
    const change = () => { tab.rows[1][column] = column ? randomUUID() : 2; };
    if (during) interceptOnce(tab, 'setValues', row => row === 4, change);
    else change();
    assert.equal(post({ ...part, done: true, offset: 2, rows: ['Yw=='] }).code, 'stale');
    assert.equal(tab.writes.length, count + Number(during));
    assert.deepEqual(post(pull()).rows, []);
  }
});

test('replacement stages behind the old head, overwrites rubbish and clears only the retired rows', () => {
  const { post, sheet } = setup();
  const old = begin(['YQ==', 'Yg==']);
  assert.ok(post(old).ok);
  assert.ok(post(push(2, ['YQ==', 'Yg==', 'Yw=='], { done: false })).ok);
  const next = begin(['ZA=='], 'second', epoch);
  assert.equal(post({ ...next, done: false }).head, 2);
  assert.deepEqual(post(pull()).rows, [[1, old.id, 'YQ=='], [2, old.id, 'Yg==']]);
  assert.equal(post({ ...pull(), epoch: 'second' }).code, 'epoch');
  assert.equal(post({ ...next, rows: ['ZQ=='], offset: 1 }).head, 2);
  assert.equal(post(pull()).code, 'epoch');
  const tab = sheet('Đồng bộ');
  assert.ok(tab.getRange(2, 1, 2, 3).isBlank());
  assert.deepEqual(tab.rows[0].slice(5), [4, 2]);
  assert.deepEqual(post({ ...pull(), epoch: 'second' }).rows, [[1, next.id, 'ZA=='], [2, next.id, 'ZQ==']]);
});

// Discover the service calls on a successful run, then interrupt each one on a fresh workbook.
function everyFailure(t, prepare) {
  const points = [];
  const baseline = setup();
  const normal = prepare(baseline);
  baseline.book.onWrite = (when, method) => points.push(when + ' ' + method);
  assert.ok(normal.run().ok);
  assert.ok(points.includes('before flush'));
  assert.ok(points.includes('after setValues'));
  t.diagnostic(points.length + ' failure points');
  points.forEach((point, index) => {
    const context = setup();
    const { run, recover } = prepare(context);
    let calls = 0, hit = false;
    context.book.onWrite = (when, method) => {
      if (calls++ === index) {
        hit = when + ' ' + method === point;
        throw Error('interrupted');
      }
    };
    const reply = run();
    delete context.book.onWrite;
    assert.ok(hit, point);
    assert.ok(reply.ok || reply.code === 'write', point);
    recover(reply, point);
  });
}

function readJournal(post) {
  const { sync, ok } = post(info);
  assert.ok(ok);
  if (!sync) {
    assert.equal(post(pull()).code, 'epoch');
    return null;
  }
  const page = post({ ...pull(), epoch: sync.epoch });
  assert.equal(page.head, sync.head);
  assert.equal(page.more, false);
  return { sync, rows: page.rows };
}

for (const scenario of ['start', 'two-call append', 'replacing start']) {
  test('every failure leaves the old or complete new journal and allows retry after pull — ' + scenario, t => {
    everyFailure(t, ({ book, post, app }) => {
      if (scenario !== 'start') assert.ok(post(begin(['YQ==', 'Yg=='])).ok);
      const old = readJournal(post);
      const rows = Array(21).fill('Yw==');
      const upload = scenario === 'start' ? begin(rows) :
        scenario === 'replacing start' ? begin(rows, 'second', epoch) : push(2, rows);
      const added = rows.map((body, i) => [upload.after + i + 1, upload.id, body]);
      const expected = {
        sync: { epoch: upload.epoch, salt, check, format: 1, head: upload.after + rows.length },
        rows: upload.start ? added : [...old.rows, ...added]
      };
      function run() {
        if (scenario === 'start') return post(upload);
        const first = post({ ...upload, rows: rows.slice(0, 1), done: false });
        if (!first.ok) return first;
        return post({ ...upload, offset: 1, rows: rows.slice(1) });
      }
      return { run, recover(reply, point) {
        const state = readJournal(post);
        if (state?.rows.length === expected.rows.length) {
          assert.deepEqual(state, expected, point);
          assert.equal(run().code, 'stale', point);
        } else {
          assert.equal(reply.ok, false, point);
          assert.deepEqual(state, old, point);
          assert.ok(run().ok, point);
        }
        assert.deepEqual(readJournal(post), expected, point);
        const key = app.PropertiesService.getScriptProperties().getProperty('sheet:Đồng bộ');
        book.deleteSheet(book.getSheets().find(tab => String(tab.id) === key));
        assert.deepEqual(post(info).sync, { epoch: upload.epoch, damaged: true }, point);
      } };
    });
  });
}

for (const existing of [false, true]) {
  test('every interrupted visible ' + (existing ? 'refresh' : 'creation') + ' preserves the journal and retries cleanly', t => {
    everyFailure(t, ({ post, sync, sheet, app, book }) => {
      if (existing) {
        sync({ notices: [notice('old')], credits, assets, gold: goldBook() });
        app.connectPhone();
      }
      assert.ok(post(begin(['YQ=='])).ok);
      const committed = readJournal(post);
      const gold = goldBook();
      gold.trades.shift();
      const run = () => post({ sync: { epoch, cursor: 1 }, notices: [notice('new', 21)], gold,
        assets: [{ ...assets[0], amount: 23 }], credits: [{ ...credits[0], owed: 25 }] });
      return { run, recover(reply, point) {
        assert.deepEqual(readJournal(post), committed, point);
        assert.ok(run().ok, point);
        const props = app.PropertiesService.getScriptProperties();
        const tab = name => book.getSheets().find(s => String(s.id) === props.getProperty('sheet:' + name));
        assert.deepEqual(tab('Giao dịch').rows.slice(1).map(row => row[0]), ['new']);
        assert.equal(tab('Báo cáo').rows[1][1], 21);
        assert.equal(tab('Tài sản').rows[1][1], 23);
        assert.equal(tab('Tín dụng').rows[1][2], 25);
        assert.deepEqual(tab('Vàng').rows.slice(1).map(row => row[0]).filter(Boolean), ['sale']);
        assert.equal(sheet('Kết nối iPhone'), undefined);
        assert.deepEqual(readJournal(post), committed);
      } };
    });
  });
}

test('replacement can restore a damaged header even after columns were removed', () => {
  const { post, sheet } = setup();
  assert.ok(post(begin(['YQ=='])).ok);
  const tab = sheet('Đồng bộ');
  tab.columns = 2;
  tab.rows.forEach(row => { row.length = 2; });
  assert.deepEqual(post(info).sync, { epoch, damaged: true });
  const next = begin(['Yg=='], 'second', epoch);
  assert.equal(post(next).head, 1);
  assert.deepEqual(post({ ...pull(), epoch: 'second' }).rows, [[1, next.id, 'Yg==']]);
});
