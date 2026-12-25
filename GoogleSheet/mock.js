const url = 'https://script.google.com/macros/s/demo/exec';

class Sheet {
  constructor(name, id, track) {
    Object.defineProperty(this, 'track', { value: track });
    Object.defineProperty(this, 'charactersRead', { value: 0, writable: true });
    this.name = name;
    this.id = id;
    Object.defineProperty(this, 'rangeCalls', { value: 0, writable: true });
    this.rows = [];
    this.charts = [];
    this.capacity = 20;
    this.columns = 26;
    this.writes = [];
    this.formats = [];
    this.deletions = [];
  }
  getSheetId() { return this.id; }
  getLastRow() {
    let last = this.rows.length;
    while (last && !this.rows[last - 1]?.some(cell => cell !== '')) last--;
    return last;
  }
  getLastColumn() { return this.rows.reduce((n, row) => Math.max(n, row.length), 0); }
  getMaxRows() { return this.capacity; }
  getMaxColumns() { return this.columns; }
  insertColumnsAfter(after, count) { this.columns += count; }
  insertRowsAfter(after, count) { this.capacity += count; }
  protect() { return this.track({ setWarningOnly: value => { this.warningOnly = value; } }, ['setWarningOnly']); }
  hideSheet() { this.isHidden = true; }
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
    this.rangeCalls++;
    if (height <= 0 || row + height - 1 > this.capacity || column + width - 1 > this.columns) {
      throw Error('Range out of bounds');
    }
    const { rows, writes, formats } = this;
    const values = () => Array.from({ length: height }, (_, i) =>
      Array.from({ length: width }, (_, j) => rows[row - 1 + i]?.[column - 1 + j] ?? ''));
    return this.track({
      isBlank: () => values().every(line => line.every(cell => cell === '')),
      getValues: () => {
        const result = values();
        for (const line of result) for (const cell of line) this.charactersRead += String(cell).length;
        return result;
      },
      getFormulas: () => values().map(line => line.map(cell =>
        typeof cell === 'string' && cell.startsWith('=') ? cell : '')),
      clearContent() {
        for (const line of rows.slice(row - 1, row - 1 + height)) {
          if (line) line.fill('', column - 1, column - 1 + width);
        }
        return this;
      },
      setValues(values) {
        writes.push([row, column, height, width]);
        if (values.length !== height) throw Error('Wrong height');
        values.forEach((line, i) => {
          if (line.length !== width) throw Error('Wrong width');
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
    }, ['clearContent', 'setValues', 'setNumberFormat', 'setFontWeight']);
  }
}

function createMock(now) {
  function track(target, names) {
    for (const name of names) {
      const original = target[name];
      target[name] = function (...args) {
        book.onWrite?.('before', name);
        const result = original.apply(this, args);
        book.onWrite?.('after', name);
        return result;
      };
    }
    return target;
  }
  let sequence = 0;
  const sheets = [];
  const book = {
    getId: () => 'book', getName: () => 'Sổ của tôi',
    getSpreadsheetTimeZone: () => 'Asia/Ho_Chi_Minh',
    getSheets: () => sheets,
    getSheetByName: name => sheets.find(s => s.name === name),
    insertSheet(name) {
      if (this.getSheetByName(name)) throw Error('Duplicate sheet');
      const sheet = track(new Sheet(name, ++sequence, track), [
        'insertRowsAfter', 'insertColumnsAfter', 'hideSheet', 'protect', 'hideColumns', 'setFrozenRows',
        'setColumnWidth', 'clearContents', 'deleteRows', 'insertChart'
      ]);
      sheets.push(sheet);
      return sheet;
    },
    deleteSheet(sheet) { sheets.splice(sheets.indexOf(sheet), 1); },
    setActiveSheet() {}
  };
  track(book, ['insertSheet', 'deleteSheet', 'setActiveSheet']);
  const properties = new Map();
  const ui = {
    ButtonSet: { OK_CANCEL: 1 }, Button: { OK: 1 },
    prompt: () => ({ getSelectedButton: () => 1, getResponseText: () => url })
  };
  let locked = false, uuid = 0;
  const app = {
    Date: now === undefined ? Date : class extends Date {
      constructor(...args) { super(...(args.length ? args : [now])); }
    },
    SpreadsheetApp: {
      getUi: () => ui, getActiveSpreadsheet: () => book,
      openById: id => { if (id !== 'book') throw Error('Unknown book'); return book; }, flush() {}
    },
    PropertiesService: { getScriptProperties: () => track({
      getProperty: key => properties.get(key) ?? null,
      setProperty: (key, value) => properties.set(key, String(value)),
      deleteProperty: key => properties.delete(key)
    }, ['setProperty', 'deleteProperty']) },
    LockService: { getScriptLock: () => ({
      tryLock() { if (locked) return false; return locked = true; },
      releaseLock() { if (!locked) throw Error('Lock already released'); locked = false; }
    }) },
    Charts: { ChartType: { COLUMN: 'column' } },
    Utilities: {
      getUuid: () => '00000000-0000-4000-8000-' + String(++uuid).padStart(12, '0'),
      parseDate(date, zone, format) {
        if (zone !== 'Asia/Ho_Chi_Minh' || format !== 'yyyy-MM-dd') throw Error('Unsupported date');
        return new Date(date + 'T00:00:00+07:00');
      },
      formatDate(date, zone, format) {
        if (format === 'yyyy-MM-dd') return new Intl.DateTimeFormat('sv-SE', { timeZone: zone }).format(date);
        if (format !== 'yyyy-MM') throw Error('Unsupported format');
        return new Intl.DateTimeFormat('sv-SE', {
          timeZone: zone, year: 'numeric', month: '2-digit'
        }).format(date);
      }
    },
    ContentService: { MimeType: { JSON: 'json' }, createTextOutput: text => ({
      text, setMimeType() { return this; }
    }) }
  };
  track(app.SpreadsheetApp, ['flush']);
  return { app, book, sheets, isLocked: () => locked };
}

if (typeof module !== 'undefined') module.exports = { createMock, url };
else Object.assign(globalThis, createMock().app);
