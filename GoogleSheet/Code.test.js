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
  }
  getSheetId() { return this.id; }
  getLastRow() { return this.rows.length; }
  getMaxRows() { return this.capacity; }
  insertRowsAfter(after, count) { this.capacity += count; }
  hideColumns(column) { this.hidden = column; }
  setFrozenRows() {}
  setColumnWidth() {}
  clearContents() { this.rows.length = 0; }
  deleteRow(row) { this.rows.splice(row - 1, 1); this.capacity--; }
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
    const rows = this.rows;
    return {
      getValues: () => Array.from({ length: height }, (_, i) =>
        Array.from({ length: width }, (_, j) => rows[row - 1 + i]?.[column - 1 + j] ?? '')),
      setValues(values) {
        assert.equal(values.length, height);
        values.forEach((line, i) => {
          assert.equal(line.length, width);
          const target = rows[row - 1 + i] ??= [];
          line.forEach((value, j) => { target[column - 1 + j] = value; });
        });
        return this;
      },
      setNumberFormat() { return this; }, setFontWeight() { return this; }
    };
  }
}

function setup() {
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
    Date,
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
        assert.equal(zone, 'Asia/Ho_Chi_Minh');
        assert.equal(format, 'yyyy-MM');
        return new Date(date.getTime() + 7 * 3600000).toISOString().slice(0, 7);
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
    assert.deepEqual(Object.keys(result).sort(), ['error', 'ok']);
    assert.equal(result.ok, false);
    assert.equal(sheets.length, 1);
  }
  assert.ok(!app.doGet().text.includes(code()));
  sync({ token: code().split('#')[1] });
  assert.equal(sheet('Kết nối iPhone'), undefined);
});

test('upserts follow sorted IDs, preserve extra columns and manual rows, delete whole rows only by ID', () => {
  const { sync, sheet, post } = setup();
  sync({ notices: [notice('a'), notice('b'), notice('c')] });
  const ledger = sheet('Giao dịch');
  assert.equal(ledger.hidden, 1);
  const [, a, b, c] = ledger.rows;
  a[8] = 'alpha';
  b[8] = 'beta';
  const manual = ['', 'manual', '', '', 100, '', '=1+1', '', 'note'];
  ledger.rows.splice(1, 3, c, manual, b, a);
  sync({ notices: [notice('a', 42), notice('b', 55), notice('d')] });
  assert.deepEqual(ledger.rows.slice(1).map(r => [r[0], r[4], r[8]]), [
    ['c', 100, undefined], ['', 100, 'note'], ['b', 55, 'beta'], ['a', 42, 'alpha'], ['d', 100, undefined]
  ]);
  assert.equal(ledger.rows[2][6], '=1+1');
  assert.equal(post({ token: 'wrong', deletedIDs: ['b'] }).ok, false);
  const before = structuredClone(ledger.rows);
  sync({});
  assert.deepEqual(ledger.rows, before);
  sync({ deletedIDs: ['a', 'c', '', 'unknown'] });
  assert.deepEqual(ledger.rows.slice(1).map(r => r[0]), ['', 'b', 'd']);
  assert.equal(ledger.rows[2][8], 'beta');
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
