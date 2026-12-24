const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const { randomUUID } = require('node:crypto');

const script = fs.readFileSync(__dirname + '/Code.gs', 'utf8');
const url = 'https://script.google.com/macros/s/demo/exec';

class Sheet {
  constructor(name, id) {
    this.name = name;
    this.id = id;
    this.rows = [];
    this.charts = [];
    this.capacity = 20;
    this.writes = [];
    this.formats = [];
    this.deletions = [];
  }
  getSheetId() { return this.id; }
  getLastRow() { return this.rows.length; }
  getMaxRows() { return this.capacity; }
  getMaxColumns() { return 26; }
  insertRowsAfter(after, count) { this.capacity += count; }
  hideColumns(column) { this.hidden = column; }
  setFrozenRows() {}
  setColumnWidth() {}
  clearContents() { this.rows.length = 0; }
  deleteRow(row) { this.deleteRows(row, 1); }
  deleteRows(row, count) {
    this.deletions.push([row, count]);
    this.rows.splice(row - 1, count);
    this.capacity -= count;
  }
  getCharts() { return this.charts; }
  insertChart(chart) { this.charts.push(chart); }
  newChart() {
    return {
      setChartType() { return this; }, setPosition() { return this; },
      setOption() { return this; }, setNumHeaders() { return this; },
      addRange(range) { this.source = range; return this; }, build() { return this; }
    };
  }
  getRange(row, column, height = 1, width = 1) {
    assert.ok(height > 0 && row + height - 1 <= this.capacity);
    const { rows, writes, formats } = this;
    return {
      getValues: () => Array.from({ length: height }, (_, i) =>
        Array.from({ length: width }, (_, j) => rows[row - 1 + i]?.[column - 1 + j] ?? '')),
      clearContent() {
        for (const line of rows.slice(row - 1, row - 1 + height)) {
          if (line) line.fill('', column - 1, column - 1 + width);
        }
        return this;
      },
      setValues(values) {
        writes.push([row, column, height, width]);
        assert.equal(values.length, height);
        values.forEach((line, i) => {
          assert.equal(line.length, width);
          const target = rows[row - 1 + i] ??= [];
          line.forEach((value, j) => { target[column - 1 + j] = value; });
        });
        return this;
      },
      setNumberFormat(format) {
        for (let i = row - 1; i < row - 1 + height; i++) {
          const line = formats[i] ??= [];
          for (let j = column - 1; j < column - 1 + width; j++) line[j] = format;
        }
        return this;
      },
      setFontWeight() { return this; }
    };
  }
}

function setup(now) {
  let sequence = 0;
  const sheets = [];
  const book = {
    getId: () => 'book', getName: () => 'Sổ của tôi',
    getSpreadsheetTimeZone: () => 'Asia/Ho_Chi_Minh',
    getSheets: () => sheets,
    getSheetByName: name => sheets.find(s => s.name === name),
    insertSheet(name) {
      assert.ok(!this.getSheetByName(name));
      const sheet = new Sheet(name, ++sequence);
      sheets.push(sheet);
      return sheet;
    },
    deleteSheet(sheet) { sheets.splice(sheets.indexOf(sheet), 1); },
    setActiveSheet() {}
  };
  const properties = new Map();
  const ui = {
    ButtonSet: { OK_CANCEL: 1 }, Button: { OK: 1 },
    prompt: () => ({ getSelectedButton: () => 1, getResponseText: () => url })
  };
  let locked = false;
  const app = {
    Date: now === undefined ? Date : class extends Date {
      constructor(...args) { super(...(args.length ? args : [now])); }
    },
    SpreadsheetApp: {
      getUi: () => ui, getActiveSpreadsheet: () => book,
      openById: id => { assert.equal(id, 'book'); return book; }, flush() {}
    },
    PropertiesService: { getScriptProperties: () => ({
      getProperty: key => properties.get(key) ?? null,
      setProperty: (key, value) => properties.set(key, String(value)),
      deleteProperty: key => properties.delete(key)
    }) },
    LockService: { getScriptLock: () => ({
      tryLock() { if (locked) return false; return locked = true; },
      releaseLock() { assert.ok(locked); locked = false; }
    }) },
    Charts: { ChartType: { COLUMN: 'column' } },
    Utilities: {
      getUuid: randomUUID,
      formatDate(date, zone, format) {
        assert.equal(format, 'yyyy-MM');
        return new Intl.DateTimeFormat('sv-SE', {
          timeZone: zone, year: 'numeric', month: '2-digit'
        }).format(date);
      }
    },
    ContentService: { MimeType: { JSON: 'json' }, createTextOutput: text => ({
      text, setMimeType() { return this; }
    }) }
  };
  vm.runInNewContext(script, app);
  const sheet = book.getSheetByName;
  const code = () => sheet('Kết nối iPhone').rows[1][0];
  app.connectPhone();
  const token = code().split('#')[1];
  function post(changes = {}) {
    const contents = JSON.stringify({ token, notices: [], assets: [], deletedIDs: [], ...changes });
    const result = app.doPost({ postData: { contents } });
    assert.equal(locked, false);
    return JSON.parse(result.text);
  }
  function sync(changes) {
    assert.deepEqual(post(changes), { ok: true, spreadsheetName: 'Sổ của tôi' });
  }
  return { app, book, sheet, post, sync, code, sheets };
}

function notice(id, amount = 100, changes = {}) {
  return { id, amount, bank: 'Techcombank', direction: 'incoming', time: Date.parse('2025-12-31T17:00:00Z'),
    memo: 'Tiền nhà', status: 'Đã tính', ...changes };
}

test('wrong or rotated code changes nothing and successful sync removes only the temporary tab', () => {
  const { app, sheet, sheets, post, sync, code } = setup();
  const first = code();
  assert.ok(first.startsWith(url + '#'));
  app.connectPhone();
  assert.equal(code(), first);
  app.rotateCode();
  assert.notEqual(code(), first);
  for (const token of [null, '', 'wrong', first.split('#')[1]]) {
    const result = post({ token, notices: [notice('x')] });
    assert.deepEqual(Object.keys(result).sort(), ['code', 'error', 'ok']);
    assert.equal(result.code, 'token');
    assert.equal(result.ok, false);
    assert.equal(sheets.length, 1);
  }
  assert.ok(!app.doGet().text.includes(code()));
  sync({ token: code().split('#')[1] });
  assert.equal(sheet('Kết nối iPhone'), undefined);
});

test('an existing ledger with a changed or missing header blocks every write', () => {
  const { app, sync, post, sheet, sheets } = setup();
  sync({ notices: [notice('keep')] });
  app.connectPhone();
  const ledger = sheet('Giao dịch');
  const header = [...ledger.rows[0]];
  for (const column of [0, 7, 8, null]) {
    ledger.rows[0] = [...header];
    if (column === null) ledger.rows.length = 0;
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
  assert.equal(JSON.parse(app.doPost({}).text).code, 'busy');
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

test('deletion rechecks IDs and deletes matching runs from the bottom', () => {
  const { sync, sheet } = setup();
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
  sync({ deletedIDs: ['a', 'b', 'c', 'd', 'e'] });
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

test('upserts follow sorted IDs, preserve extra columns and manual rows, delete whole rows only by ID', () => {
  const { sync, sheet, post } = setup();
  sync({ notices: [notice('a'), notice('b'), notice('c')] });
  const ledger = sheet('Giao dịch');
  assert.equal(ledger.hidden, 1);
  const [, a, b, c] = ledger.rows;
  a[9] = 'alpha';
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
  assert.deepEqual(ledger.rows.slice(1).map(r => r[0]), ['', 'b', 'd']);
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
