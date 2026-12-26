// Dán toàn bộ tệp vào Apps Script của bảng tính riêng của bạn.
const SETUP = 'Kết nối iPhone';
const LEDGER = 'Giao dịch';
const LEDGER_HEADER = ['Mã', 'Ngày giờ', 'Ngân hàng', 'Loại', 'Tiền vào', 'Tiền ra', 'Nội dung', 'Trạng thái', 'Danh mục'];
const REPORT = 'Báo cáo';
const ASSETS = 'Tài sản';
const CREDITS = 'Tín dụng';
const CREDIT_HEADER = ['Tên', 'Loại', 'Còn lại', 'Hạn mức', 'Cần trả kỳ này', 'Hạn trả', 'Cập nhật'];
const CREDIT_KINDS = { card: 'Thẻ tín dụng, ví trả sau', loan: 'Khoản vay, trả góp', lent: 'Cho vay' };
const GOLD = 'Vàng';
const GOLD_HEADER = ['Mã', 'Ngày', 'Loại', 'Loại vàng', 'Chỉ', 'Giá mỗi chỉ', 'Thành tiền', 'Lãi/lỗ đã chốt', 'Ghi chú'];
const GOLD_LABELS = ['Trên iPhone', 'SJC (chỉ)', 'Nhẫn 9999 (chỉ)', 'Giá vốn', 'Giá trị hiện tại',
  'Lãi/lỗ đã chốt', 'Lãi/lỗ tạm tính'];

function onOpen() {
  SpreadsheetApp.getUi().createMenu('Sổ giao dịch')
    .addItem(SETUP, 'connectPhone')
    .addItem('Tạo mã mới', 'rotateCode')
    .addToUi();
}

function connectPhone() { showCode_(false); }
function rotateCode() { showCode_(true); }

function showCode_(replace) {
  const ui = SpreadsheetApp.getUi();
  const answer = ui.prompt(SETUP, 'Dán URL ứng dụng web đã triển khai (kết thúc bằng /exec).', ui.ButtonSet.OK_CANCEL);
  if (answer.getSelectedButton() !== ui.Button.OK) return;
  const url = answer.getResponseText().trim();
  if (!/^https:\/\/script\.google\.com\/(?:macros|a\/macros\/[a-zA-Z0-9.-]+)\/s\/[\w-]+\/exec$/.test(url)) {
    ui.alert('URL ứng dụng web không hợp lệ.');
    return;
  }

  const lock = LockService.getScriptLock();
  if (!lock.tryLock(5000)) {
    ui.alert('Đang đồng bộ. Hãy thử lại.');
    return;
  }
  try {
    const book = SpreadsheetApp.getActiveSpreadsheet();
    const props = PropertiesService.getScriptProperties();
    props.setProperty('book', book.getId());
    let token = props.getProperty('token');
    if (!token || replace) {
      token = Utilities.getUuid() + Utilities.getUuid();
      props.setProperty('token', token);
    }
    const sheet = ownedSheet_(book, props, SETUP);
    sheet.getRange(1, 1, 2, 1).setValues([
      ['Trên iPhone, dán mã ở A2 vào Sổ giao dịch → Báo cáo → Google Sheet. Dùng cùng mã này cho iPad.'],
      [url + '#' + token]
    ]);
    sheet.setColumnWidth(1, 800);
    book.setActiveSheet(sheet);
    SpreadsheetApp.flush();
  } finally {
    lock.releaseLock();
  }
}

// Chỉ nhận diện trang tính bằng mã đã lưu, kể cả khi người dùng đổi tên.
function findSheet_(book, props, name) {
  const id = props.getProperty('sheet:' + name);
  return book.getSheets().find(sheet => String(sheet.getSheetId()) === id);
}

function ownedSheet_(book, props, name) {
  const existing = findSheet_(book, props, name);
  if (existing) return existing;
  let title = name;
  while (book.getSheetByName(title)) title += ' (app)';
  const sheet = book.insertSheet(title);
  props.setProperty('sheet:' + name, String(sheet.getSheetId()));
  return sheet;
}

function doGet() {
  return ContentService.createTextOutput('Sổ giao dịch');
}

function json_(result) {
  return ContentService.createTextOutput(JSON.stringify({ version: VERSION, ...result }))
    .setMimeType(ContentService.MimeType.JSON);
}

const BUSY = { ok: false, code: 'busy', error: 'Đang đồng bộ. Hãy thử lại.' };

function doPost(event) {
  let lock, locked;
  try {
    lock = LockService.getScriptLock();
    locked = lock.tryLock(5000);
    if (!locked) return json_(BUSY);
    const invalid = () => json_({ ok: false, code: 'data', error: 'Dữ liệu không hợp lệ.' });
    let data;
    try { data = JSON.parse(event.postData.contents); } catch (_) { return invalid(); }
    if (!data || typeof data !== 'object' || Array.isArray(data)) return invalid();
    const props = PropertiesService.getScriptProperties();
    if (!data.token || data.token !== props.getProperty('token')) {
      return json_({ ok: false, code: 'token', error: 'Mã kết nối không đúng.' });
    }
    if ('action' in data) {
      if (['syncInfo', 'syncPull', 'syncPush', 'syncStop'].includes(data.action)) {
        return json_(syncAction_(data, props));
      }
      return json_(backupAction_(data, props));
    }
    if (![data.notices, data.assets, data.deletedIDs].every(Array.isArray) ||
        !data.deletedIDs.every(id => typeof id === 'string') ||
        !data.notices.every(n => n && typeof n.id === 'string' && n.id && validTimestamp_(n.time) &&
          (n.status !== 'Đã tính' || ['incoming', 'outgoing'].includes(n.direction)) &&
          ((n.status === 'Cần xem lại' && n.amount == null) || Number.isSafeInteger(n.amount))) ||
        conflictingIDs_(data.notices, data.deletedIDs) ||
        !data.assets.every(a => a && Number.isSafeInteger(a.amount) && Number.isSafeInteger(a.percent) &&
          validTimestamp_(a.updated)) ||
        !Number.isSafeInteger(data.assets.reduce((sum, a) => sum + a.amount, 0))) {
      return invalid();
    }

    if (data.credits !== undefined && (!Array.isArray(data.credits) || !data.credits.every(validCredit_))) return invalid();
    if (data.gold !== undefined && !validGold_(data.gold)) return invalid();

    // Ứng dụng web không có bảng tính đang mở như khi chạy từ trình đơn.
    const book = SpreadsheetApp.openById(props.getProperty('book'));
    const { sync } = journal_(book, props);
    if (sync?.damaged) return json_(SYNC_LAYOUT);
    if (sync) {
      if (data.sync?.epoch !== sync.epoch) {
        return json_({ ok: false, code: 'syncOn', error: 'Hãy kết nối thiết bị này với phiên đồng bộ hiện tại.' });
      }
      if (data.sync.cursor !== sync.head) return json_(STALE);
      if (!data.credits) data.credits = [];
      if (!data.gold) data.gold = { trades: [], deletedIDs: [], sjc: 0, ring: 0, cost: 0, realised: 0 };
    } else if ('sync' in data) return json_(WRONG_EPOCH);

    const creditSheet = findSheet_(book, props, CREDITS);
    const creditBlank = !creditSheet || !creditSheet.getLastRow();
    if (data.credits && creditSheet && !hasHeader_(creditSheet, CREDIT_HEADER, creditBlank)) {
      return json_({ ok: false, code: 'creditLayout', error: 'Các cột của trang Tín dụng đã bị đổi.' });
    }
    const goldSheet = findSheet_(book, props, GOLD);
    const goldBlank = !goldSheet || !goldSheet.getLastRow();
    const goldLayout = goldSheet ? goldLayout_(goldSheet) : 'blank';
    if (!goldLayout) {
      return json_({ ok: false, code: 'goldLayout', error: 'Các cột của trang Vàng đã bị đổi.' });
    }
    const header = LEDGER_HEADER;
    const ledger = ownedSheet_(book, props, LEDGER);
    const ledgerBlank = !ledger.getLastRow();
    if (!hasHeader_(ledger, header, ledgerBlank)) {
      return json_({ ok: false, code: 'layout', error: 'Cột A đến I của trang Giao dịch đã bị đổi.' });
    }
    if (ledgerBlank) {
      const range = ledger.getRange(1, 1, 1, header.length);
      checkHeader_(ledger, header, true);
      range.setValues([header]).setFontWeight('bold');
      ledger.setFrozenRows(1);
      ledger.hideColumns(1);
      ledger.setColumnWidth(2, 160);
    }
    updateLedger_(ledger, data.notices, data.deletedIDs, !!sync);
    const zone = reportZone_(data.timeZone, book.getSpreadsheetTimeZone());
    const reportRows = managedRows_(ledger, header.length);
    checkHeader_(ledger, header);
    writeReport_(ownedSheet_(book, props, REPORT), reportRows, zone);
    if (data.assets.length) writeAssets_(ownedSheet_(book, props, ASSETS), data.assets);
    else if (sync) {
      const assets = findSheet_(book, props, ASSETS);
      if (assets && assets.getLastRow() > 1) assets.getRange(2, 1, assets.getLastRow() - 1, 4).clearContent();
    }
    if (data.credits && (data.credits.length || creditSheet)) {
      writeCredits_(creditSheet || ownedSheet_(book, props, CREDITS), data.credits, zone, book.getSpreadsheetTimeZone(), creditBlank);
    }
    if (data.gold && (data.gold.trades.length || goldSheet)) {
      writeGold_(goldSheet || ownedSheet_(book, props, GOLD), data.gold, book.getSpreadsheetTimeZone(), goldLayout, goldBlank, !!sync);
    }
    SpreadsheetApp.flush();
    const setup = findSheet_(book, props, SETUP);
    if (setup) {
      book.deleteSheet(setup);
      props.deleteProperty('sheet:' + SETUP);
    }
    return json_({ ok: true, spreadsheetName: book.getName() });
  } catch (error) {
    if (error === BUSY || error === SYNC_LAYOUT) return json_(error);
    return json_({ ok: false, code: 'write', error: 'Không cập nhật được bảng tính.' });
  } finally {
    if (locked) lock.releaseLock();
  }
}

function literal_(value) {
  const text = String(value ?? '');
  return /^\s*[=+@-]/.test(text) ? "'" + text : text;
}

function ensureRows_(sheet, count) {
  const capacity = sheet.getMaxRows();
  if (count > capacity) sheet.insertRowsAfter(capacity, count - capacity);
}

function managedRows_(sheet, width) {
  const last = sheet.getLastRow();
  const rows = last > 1 ? sheet.getRange(2, 1, last - 1, width).getValues() : [];
  if (sheet.getLastRow() !== last) throw BUSY;
  return rows;
}

function cellValue_(value) {
  if (value instanceof Date) return value.getTime();
  return typeof value === 'string' ? value.replace(/^'/, '') : value;
}

// These final reads narrow the race with human edits. Sheets cannot make the check and write atomic.
function checkIDs_(sheet, row, expected) {
  const ids = sheet.getRange(row, 1, expected.length, 1).getValues();
  if (ids.some(([id], i) => id !== expected[i])) throw BUSY;
}

function removedIDs_(rows, records, deletedIDs, complete) {
  if (!complete) return new Set(deletedIDs.filter(Boolean));
  const keep = new Set(records.map(record => record.id));
  const removed = new Set();
  for (const [raw] of rows) {
    const id = cellValue_(raw);
    if (id && !keep.has(id)) removed.add(id);
  }
  return removed;
}

function updateLedger_(sheet, notices, deletedIDs, complete) {
  let rows = managedRows_(sheet, LEDGER_HEADER.length);
  const deleted = removedIDs_(rows, notices, deletedIDs, complete);
  function userCells(row, count) {
    const width = sheet.getLastColumn() - LEDGER_HEADER.length;
    if (width <= 0) return null;
    const cells = sheet.getRange(row, 10, count, width);
    return cells.isBlank() ? null : JSON.stringify(cells.getValues());
  }
  // Work upwards so removing rows below never shifts a pending run.
  for (let end = rows.length; deleted.size && end > 0;) {
    if (!deleted.has(cellValue_(rows[end - 1][0]))) {
      end--;
      continue;
    }
    let start = end - 1;
    const keep = userCells(start + 2, 1);
    while (!keep && start && deleted.has(cellValue_(rows[start - 1][0])) && !userCells(start + 1, 1)) start--;
    const row = start + 2, count = end - start;
    const range = sheet.getRange(row, 1, count, LEDGER_HEADER.length);
    if (userCells(row, count) !== keep) throw BUSY;
    checkIDs_(sheet, row, rows.slice(start, end).map(line => line[0]));
    checkHeader_(sheet, LEDGER_HEADER);
    if (keep) range.clearContent();
    else sheet.deleteRows(row, count);
    end = start;
  }
  if (deleted.size) rows = managedRows_(sheet, LEDGER_HEADER.length);

  const updates = new Map();
  for (const notice of notices) {
    const incoming = notice.direction === 'incoming';
    const outgoing = notice.direction === 'outgoing';
    const amount = notice.status === 'Cần xem lại' ? '' : (notice.amount ?? '');
    updates.set(notice.id, [
      literal_(notice.id), new Date(notice.time), literal_(notice.bank),
      incoming ? 'Tiền vào' : outgoing ? 'Tiền ra' : '',
      incoming ? amount : '', outgoing ? amount : '',
      notice.status === 'Cần xem lại' ? '' : literal_(notice.memo), literal_(notice.status),
      literal_(notice.category || 'Chưa phân loại')
    ]);
  }

  // Chỉ ghi từng nhóm dòng liên tiếp thuộc ứng dụng, không đụng tới cột từ J trở đi.
  writeUpdates_(sheet, LEDGER_HEADER, rows, updates, (row, count) => {
    sheet.getRange(row, 9, count, 1).setNumberFormat('@');
    sheet.getRange(row, 2, count, 1).setNumberFormat('dd/MM/yyyy HH:mm:ss');
    sheet.getRange(row, 5, count, 2).setNumberFormat('#,##0');
  });
}

function writeUpdates_(sheet, header, rows, updates, format) {
  const changes = rows.map(row => {
    const id = cellValue_(row[0]);
    const value = updates.get(id);
    if (value && value.some((cell, i) => cellValue_(cell) !== cellValue_(row[i]))) return value;
  });
  for (const row of rows) updates.delete(cellValue_(row[0]));
  ensureRows_(sheet, rows.length + updates.size + 1);
  function write(start, values) {
    const row = start + 2, count = values.length;
    const range = sheet.getRange(row, 1, count, values[0].length);
    checkHeader_(sheet, header);
    format(row, count);
    if (start < rows.length) checkIDs_(sheet, row, rows.slice(start, start + count).map(line => line[0]));
    else if (!range.isBlank()) throw BUSY;
    checkHeader_(sheet, header);
    range.setValues(values);
  }
  writeRuns_(changes, write);
  if (updates.size) write(rows.length, Array.from(updates.values()));
}

function writeAssets_(sheet, assets) {
  const rows = assets.map(a => [literal_(a.name), a.amount, a.percent / 100, new Date(a.updated)]);
  const total = assets.reduce((sum, a) => sum + a.amount, 0);
  rows.push(['Tổng', total, total > 0 ? 1 : 0, '']);
  sheet.getRange(1, 1, sheet.getMaxRows(), 4).clearContent();
  ensureRows_(sheet, rows.length + 1);
  sheet.getRange(1, 1, 1, 4).setValues([['Danh mục', 'Số tiền', 'Tỷ lệ', 'Cập nhật']]).setFontWeight('bold');
  sheet.getRange(2, 1, rows.length, 4).setValues(rows);
  sheet.getRange(2, 2, rows.length, 1).setNumberFormat('#,##0');
  sheet.getRange(2, 3, rows.length, 1).setNumberFormat('0%');
  sheet.setColumnWidth(4, 160);
  sheet.getRange(2, 4, assets.length, 1).setNumberFormat('dd/MM/yyyy HH:mm:ss');
  sheet.getRange(rows.length + 1, 1, 1, 4).setFontWeight('bold');
  sheet.setFrozenRows(1);
}

function validTimestamp_(n) {
  return Number.isSafeInteger(n) && Number.isFinite(new Date(n).getTime());
}

function validCredit_(row) {
  const amount = n => n == null || (Number.isSafeInteger(n) && n >= 0);
  return row && typeof row.name === 'string' && row.name.trim() && Object.keys(CREDIT_KINDS).includes(row.kind) &&
    Number.isSafeInteger(row.owed) && amount(row.limit) && amount(row.toPay) &&
    (row.due == null || validTimestamp_(row.due)) && validTimestamp_(row.updated);
}

function hasHeader_(sheet, header, blank = false) {
  if (sheet.getMaxColumns() < header.length) return false;
  if (blank) return !sheet.getLastRow();
  const cells = sheet.getRange(1, 1, 1, header.length).getValues()[0];
  return header.every((label, i) => cells[i] === label);
}

function checkHeader_(sheet, header, blank = false) {
  if (!hasHeader_(sheet, header, blank)) throw BUSY;
}

function writeCredits_(sheet, credits, zone, sheetZone, blank) {
  const width = CREDIT_HEADER.length;
  const rows = credits.map(c => {
    const due = c.due == null ? '' : Utilities.parseDate(
      Utilities.formatDate(new Date(c.due), zone, 'yyyy-MM-dd'), sheetZone, 'yyyy-MM-dd');
    return [literal_(c.name), CREDIT_KINDS[c.kind], c.owed, c.limit ?? '', c.toPay ?? '', due, new Date(c.updated)];
  });
  ensureRows_(sheet, rows.length + 1);
  const header = sheet.getRange(1, 1, 1, width);
  checkHeader_(sheet, CREDIT_HEADER, blank);
  if (blank) header.setValues([CREDIT_HEADER]).setFontWeight('bold');
  sheet.setFrozenRows(1);
  const stale = sheet.getLastRow() - rows.length - 1;
  if (stale > 0) {
    const range = sheet.getRange(rows.length + 2, 1, stale, width);
    checkHeader_(sheet, CREDIT_HEADER);
    range.clearContent();
  }
  if (!rows.length) return;
  sheet.setColumnWidth(2, 190);
  sheet.setColumnWidth(7, 160);
  sheet.getRange(2, 1, rows.length, 1).setNumberFormat('@');
  sheet.getRange(2, 3, rows.length, 3).setNumberFormat('#,##0');
  sheet.getRange(2, 6, rows.length, 1).setNumberFormat('dd/MM/yyyy');
  sheet.getRange(2, 7, rows.length, 1).setNumberFormat('dd/MM/yyyy HH:mm:ss');
  const range = sheet.getRange(2, 1, rows.length, width);
  checkHeader_(sheet, CREDIT_HEADER);
  range.setValues(rows);
}

function reportZone_(zone, fallback) {
  if (typeof zone !== 'string' || !/^[A-Za-z]/.test(zone)) return fallback;
  try {
    // Utilities.formatDate có thể dùng GMT khi tên múi giờ không hợp lệ.
    new Intl.DateTimeFormat('en', { timeZone: zone });
    return zone;
  } catch (_) {
    return fallback;
  }
}

function writeReport_(sheet, rows, zone) {
  const months = new Map();
  const quarters = new Map();
  const years = new Map();
  const current = Utilities.formatDate(new Date(), zone, 'yyyy-MM');
  const byMonth = new Map();
  const byYear = new Map();
  function add(table, key, incoming, outgoing) {
    const pair = table.get(key) || [0, 0];
    if (typeof incoming === 'number') pair[0] += incoming;
    if (typeof outgoing === 'number') pair[1] += outgoing;
    table.set(key, pair);
  }

  // Tính cả các giao dịch cũ còn trên bảng tính khi cài lại ứng dụng.
  const seen = new Set();
  for (const [rawID, date, , , incoming, outgoing, , status, category] of rows) {
    const id = cellValue_(rawID);
    if (!id || seen.has(id)) continue;
    seen.add(id);
    if (status !== 'Đã tính' || !(date instanceof Date)) continue;
    const key = Utilities.formatDate(date, zone, 'yyyy-MM');
    const year = key.slice(0, 4);
    const refund = typeof incoming === 'number' && cellValue_(category) === 'Hoàn tiền';
    const income = refund ? 0 : incoming;
    const spending = refund ? -incoming : outgoing;
    add(months, key, income, spending);
    add(quarters, year + '-Q' + Math.ceil(Number(key.slice(5)) / 3), income, spending);
    add(years, year, income, spending);
    if (typeof outgoing === 'number' && year === current.slice(0, 4)) {
      const name = cellValue_(category) || 'Chưa phân loại';
      add(byYear, name, null, outgoing);
      if (key === current) add(byMonth, name, null, outgoing);
    }
  }

  // Chỉ chuyển phần hoàn vượt số đã chi sang tiền vào sau khi cộng đủ cả kỳ.
  for (const table of [months, quarters, years]) {
    for (const pair of table.values()) {
      if (pair[1] < 0) {
        pair[0] -= pair[1];
        pair[1] = 0;
      }
    }
  }

  const height = sheet.getMaxRows();
  for (const column of [1, 6, 11]) sheet.getRange(1, column, height, 4).clearContent();
  for (const column of [16, 20, 24]) sheet.getRange(1, column, height, 3).clearContent();
  ensureRows_(sheet, Math.max(13, months.size + 1, byYear.size + 1));
  sheet.setFrozenRows(1);
  const label = key => key.includes('-') ? key.slice(5) + '/' + key.slice(0, 4) : key;
  function writeTable(column, title, table) {
    const header = [title, 'Tiền vào', 'Tiền ra', 'Chênh lệch'];
    sheet.getRange(1, column, 1, 4).setValues([header]).setFontWeight('bold');
    if (!table.size) return;
    const values = Array.from(table.keys()).sort().reverse().map(key => {
      const [incoming, outgoing] = table.get(key);
      return [label(key), incoming, outgoing, incoming - outgoing];
    });
    sheet.getRange(2, column, values.length, 1).setNumberFormat('@');
    sheet.getRange(2, column + 1, values.length, 3).setNumberFormat('#,##0');
    sheet.getRange(2, column, values.length, 4).setValues(values);
  }
  writeTable(1, 'Tháng', months);
  writeTable(6, 'Quý', quarters);
  writeTable(11, 'Năm', years);

  function writeCategories(column, period, table) {
    const header = ['Chi theo danh mục ' + period, 'Tiền ra', 'Tỷ lệ'];
    sheet.getRange(1, column, 1, 3).setValues([header]).setFontWeight('bold');
    sheet.setColumnWidth(column, 210);
    if (!table.size) return;
    const total = Array.from(table.values()).reduce((sum, pair) => sum + pair[1], 0);
    const values = Array.from(table, ([name, pair]) => [
      literal_(name), pair[1], total ? Math.floor(pair[1] * 100 / total) : 0
    ]).sort((a, b) => b[1] - a[1]);
    // Chia phần trăm còn thiếu cho các dòng có phần dư lớn nhất, như trong ứng dụng.
    if (total > 0) {
      const missing = 100 - values.reduce((sum, row) => sum + row[2], 0);
      const order = [...values].sort((a, b) => (b[1] * 100 % total) - (a[1] * 100 % total));
      for (const row of order.slice(0, missing)) row[2]++;
    }
    for (const row of values) row[2] /= 100;
    sheet.getRange(2, column, values.length, 1).setNumberFormat('@');
    sheet.getRange(2, column + 1, values.length, 1).setNumberFormat('#,##0');
    sheet.getRange(2, column + 2, values.length, 1).setNumberFormat('0%');
    sheet.getRange(2, column, values.length, 3).setValues(values);
  }
  writeCategories(20, label(current), byMonth);
  writeCategories(24, current.slice(0, 4), byYear);

  // Vùng nguồn cố định giúp biểu đồ tự cập nhật, kể cả tháng không có giao dịch.
  const [year, month] = current.split('-').map(Number);
  const recent = [['Tháng', 'Tiền vào', 'Tiền ra']];
  for (let i = 11; i >= 0; i--) {
    const key = new Date(Date.UTC(year, month - 1 - i, 1)).toISOString().slice(0, 7);
    recent.push([label(key), ...(months.get(key) || [0, 0])]);
  }
  const source = sheet.getRange(1, 16, 13, 3);
  sheet.getRange(2, 16, 12, 1).setNumberFormat('@');
  sheet.getRange(2, 17, 12, 2).setNumberFormat('#,##0');
  source.setValues(recent);
  if (!sheet.getCharts().length) {
    const chart = sheet.newChart().setChartType(Charts.ChartType.COLUMN)
      .addRange(source).setNumHeaders(1).setPosition(15, 16, 0, 0).setOption('width', 380)
      .setOption('title', 'Dòng tiền 12 tháng gần nhất').build();
    sheet.insertChart(chart);
  }
}

function conflictingIDs_(rows, deletedIDs) {
  const deleted = new Set(deletedIDs);
  return rows.some(row => deleted.has(row.id));
}

function validGold_(gold) {
  const optional = n => n == null || Number.isSafeInteger(n);
  const quantity = n => Number.isFinite(n) && Math.abs(n) <= Number.MAX_SAFE_INTEGER;
  return gold && Array.isArray(gold.deletedIDs) && gold.deletedIDs.every(id => typeof id === 'string' && id) &&
    [gold.sjc, gold.ring].every(quantity) && [gold.cost, gold.realised].every(Number.isSafeInteger) &&
    optional(gold.value) && optional(gold.unrealised) && Array.isArray(gold.trades) &&
    gold.trades.every(t => t && typeof t.id === 'string' && t.id && typeof t.isBuy === 'boolean' &&
      typeof t.date === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(t.date) &&
      Number.isFinite(Date.parse(t.date)) && new Date(t.date).toISOString().slice(0, 10) === t.date &&
      quantity(t.chi) && [t.pricePerChi, t.total].every(Number.isSafeInteger) && optional(t.realised) &&
      ['SJC', 'Nhẫn 9999'].includes(t.kind) && t.chi > 0 && t.pricePerChi > 0 && typeof t.note === 'string') &&
    !conflictingIDs_(gold.trades, gold.deletedIDs);
}

function goldLayout_(sheet) {
  if (sheet.getMaxColumns() < 12 || sheet.getMaxRows() < GOLD_LABELS.length) return false;
  if (!sheet.getLastRow()) return 'blank';
  if (!hasHeader_(sheet, GOLD_HEADER)) return false;
  return summaryLayout_(sheet.getRange(1, 11, GOLD_LABELS.length, 2));
}

function summaryLayout_(block) {
  if (block.isBlank()) return 'blank';
  const summary = block.getValues();
  return summary[0][1] === 'Giá trị' &&
    GOLD_LABELS.every((label, i) => summary[i][0] === label) ? 'labeled' : null;
}

function writeGold_(sheet, gold, zone, layout, blank, complete) {
  if (blank) {
    const header = sheet.getRange(1, 1, 1, GOLD_HEADER.length);
    checkHeader_(sheet, GOLD_HEADER, true);
    header.setValues([GOLD_HEADER]).setFontWeight('bold');
    sheet.hideColumns(1);
    sheet.setFrozenRows(1);
    sheet.setColumnWidth(11, 150);
  }

  const rows = managedRows_(sheet, GOLD_HEADER.length);
  // K:L can extend below the last trade.
  while (rows.length && rows[rows.length - 1].every(cell => cell === '')) rows.pop();
  // Clear only A:I. Deleting a whole row would move the summary and user columns.
  const deleted = removedIDs_(rows, gold.trades, gold.deletedIDs, complete);
  const removals = rows.map(([id]) => deleted.has(cellValue_(id)) && id);
  writeRuns_(removals, (start, ids) => {
    const range = sheet.getRange(start + 2, 1, ids.length, 9);
    checkIDs_(sheet, start + 2, ids);
    checkHeader_(sheet, GOLD_HEADER);
    range.clearContent();
  });

  const updates = new Map();
  for (const trade of gold.trades) {
    updates.set(trade.id, [literal_(trade.id), Utilities.parseDate(trade.date, zone, 'yyyy-MM-dd'),
      trade.isBuy ? 'Mua' : 'Bán', literal_(trade.kind), trade.chi, trade.pricePerChi, trade.total,
      trade.realised ?? '', literal_(trade.note)]);
  }
  writeUpdates_(sheet, GOLD_HEADER, rows, updates, (row, size) => {
    sheet.getRange(row, 2, size, 1).setNumberFormat('dd/MM/yyyy');
    sheet.getRange(row, 5, size, 1).setNumberFormat('0.####');
    sheet.getRange(row, 6, size, 3).setNumberFormat('#,##0');
  });

  const amounts = ['Giá trị', gold.sjc, gold.ring, gold.cost, gold.value ?? '', gold.realised, gold.unrealised ?? ''];
  const block = sheet.getRange(1, 11, GOLD_LABELS.length, 2);
  if (summaryLayout_(block) !== layout) throw BUSY;
  checkHeader_(sheet, GOLD_HEADER);
  block.setValues(GOLD_LABELS.map((label, i) => [label, amounts[i]]));
  sheet.getRange(1, 11, 1, 2).setFontWeight('bold');
  sheet.getRange(2, 12, 2, 1).setNumberFormat('0.####');
  sheet.getRange(4, 12, 4, 1).setNumberFormat('#,##0');
}

function writeRuns_(changes, write) {
  for (let i = 0; i < changes.length;) {
    if (!changes[i]) {
      i++;
      continue;
    }
    const start = i;
    while (i < changes.length && changes[i]) i++;
    write(start, changes.slice(start, i));
  }
}

// The app asks for a new copy of this script when it needs a higher version.
const VERSION = 4;
const BACKUPS = 'Sao lưu';
const PART_SIZE = 45000;

const SYNC = 'Đồng bộ';
const PAGE_SIZE = 700000;
const SYNC_LAYOUT = { ok: false, code: 'syncLayout', error: 'Bố cục trang Đồng bộ đã bị thay đổi.' };
const STALE = { ok: false, code: 'stale', error: 'Dữ liệu đã thay đổi. Hãy đồng bộ lại.' };
const WRONG_EPOCH = { ok: false, code: 'epoch', error: 'Phiên đồng bộ đã thay đổi.' };

function hasData_(book, props) {
  // Chỉ xét các cột dữ liệu, bỏ qua phần tổng hợp vàng ở K–L.
  return [[LEDGER, LEDGER_HEADER.length], [ASSETS, 4], [CREDITS, CREDIT_HEADER.length],
    [GOLD, GOLD_HEADER.length]].some(([name, width]) => {
    const tab = findSheet_(book, props, name);
    const last = tab ? tab.getLastRow() : 0;
    return last > 1 && !tab.getRange(2, 1, last - 1, width).isBlank();
  });
}

function validEpoch_(value) {
  return typeof value === 'string' && value.length > 0 && value.length <= PART_SIZE && !/['\r\n]/.test(value);
}

function validSession_(epoch, salt, check) {
  return validEpoch_(epoch) && typeof salt === 'string' && /^[A-Za-z0-9+/]{22}==$/.test(salt) &&
    typeof check === 'string' && check.length <= PART_SIZE && check.length % 4 === 0 &&
    /^[A-Za-z0-9+/]+={0,2}$/.test(check);
}

const MAX_HEAD = 100000;
const EPOCH_KEY = 'sync:epoch';

function sheetNumber_(value) {
  if (typeof value === 'string' && /^\d+$/.test(value)) value = Number(value);
  return Number.isSafeInteger(value) ? value : NaN;
}

function journal_(book, props) {
  const raw = props.getProperty(EPOCH_KEY);
  // Earlier deployments stored only the epoch.
  let mark;
  try { mark = JSON.parse(raw); } catch (_) {}
  if (mark?.epoch === undefined) mark = { epoch: raw };
  const sheet = findSheet_(book, props, SYNC);
  if (sheet && sheet.getMaxColumns() >= 7) {
    const range = sheet.getRange(1, 1, 1, 7);
    const [label, epoch, salt, check, format, row, count] = range.getValues()[0].map(cellValue_);
    const first = sheetNumber_(row), head = sheetNumber_(count);
    if (label === 'Mã phiên' && sheetNumber_(format) === 1 && validSession_(epoch, salt, check) &&
        first >= 2 && head >= 0 && head <= MAX_HEAD && first + head - 1 <= sheet.getMaxRows() &&
        !range.getFormulas()[0].some(Boolean)) {
      const matches = p => p?.epoch === epoch && p.first === first && p.head === head;
      if (mark.head !== undefined && !matches(mark) && !matches(mark.next)) {
        return { sheet, first, sync: { epoch: mark.epoch || epoch, damaged: true } };
      }
      // Settle on the header before anything else is staged. An abandoned intention must not stay valid.
      const settled = JSON.stringify({ epoch, first, head });
      if (raw !== settled) props.setProperty(EPOCH_KEY, settled);
      return { sheet, first, sync: { epoch, salt, check, format: 1, head } };
    }
  }
  const { epoch } = mark;
  return { sheet, first: 2, sync: epoch ? { epoch, damaged: true } : null };
}

function readPage_({ sheet, first, sync: { head } }, after) {
  if (after > head) return SYNC_LAYOUT;
  const rows = [];
  let size = 0, chunk = 16;
  while (after < head && size < PAGE_SIZE) {
    const range = sheet.getRange(first + after, 1, Math.min(chunk, head - after), 3);
    for (const [sequence, rawID, rawBody] of range.getValues()) {
      const id = cellValue_(rawID), body = cellValue_(rawBody);
      if (sheetNumber_(sequence) !== after + 1 || typeof id !== 'string' || !id.trim() ||
          typeof body !== 'string' || !body.trim()) return SYNC_LAYOUT;
      if (rows.length && size + body.length > PAGE_SIZE) return { ok: true, head, more: true, rows };
      rows.push([++after, id, body]);
      size += body.length;
    }
    chunk = Math.min(1000, Math.ceil((PAGE_SIZE - size) * rows.length / size));
  }
  return { ok: true, head, more: after < head, rows };
}

function validBody_(body) {
  if (typeof body !== 'string' || !body.length || body.length > PART_SIZE || body.length % 4 ||
      !/^[A-Za-z0-9+/]+={0,2}$/.test(body)) return false;
  // Unused bits in the last base64 digit must be zero.
  if (body.endsWith('==')) return /[AQgw]==$/.test(body);
  return !body.endsWith('=') || /[AEIMQUYcgkosw048]=$/.test(body);
}

function staged_(sheet, row, after, count, id) {
  if (!count) return true;
  if (!sheet || sheet.getMaxColumns() < 2 || row + count - 1 > sheet.getMaxRows()) return false;
  return sheet.getRange(row, 1, count, 2).getValues().every(([sequence, owner], i) =>
    sheetNumber_(sequence) === after + i + 1 && owner === id);
}

function appendJournal_(book, props, journal, data) {
  const invalid = { ok: false, code: 'data' };
  const { epoch, after, id, offset, rows, done, start } = data;
  const { sync } = journal;
  let { sheet, first } = journal;
  if (start !== undefined) {
    if (!start || start.epoch !== epoch || !validSession_(epoch, start.salt, start.check) || after !== 0 ||
        (start.replacing !== null && !validEpoch_(start.replacing))) return invalid;
    if (start.replacing !== (sync && sync.epoch)) return STALE;
    if (epoch === start.replacing) return invalid;
  } else if (after !== sync.head) return STALE;
  if (typeof id !== 'string' || !/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i.test(id) ||
      !Number.isSafeInteger(offset) || offset < 0 || typeof done !== 'boolean' ||
      !Array.isArray(rows) || rows.length > 1000 || (!rows.length && !start) ||
      !rows.every(validBody_) || rows.reduce((n, body) => n + body.length, 0) > PAGE_SIZE) return invalid;
  const head = after + offset + rows.length;
  if (head > MAX_HEAD) return { ok: false, code: 'syncFull', error: 'Nhật ký đồng bộ đã đầy.' };

  if (start && sync) {
    if (!sync.damaged) first += sync.head;
    else {
      // Without a readable header the last used row moves as each part is staged.
      if (!offset) {
        first = sheet ? Math.max(2, sheet.getLastRow() + 1) : 2;
        props.setProperty('sync:first', String(first));
      } else {
        first = sheetNumber_(props.getProperty('sync:first'));
        if (!(first >= 2)) return STALE;
      }
    }
  }
  const row = first + after;
  if (!staged_(sheet, row, after, offset, id)) return STALE;
  if (!sheet) {
    sheet = ownedSheet_(book, props, SYNC);
    try { sheet.hideSheet(); } catch (_) {}
    try { sheet.protect().setWarningOnly(true); } catch (_) {}
  } else if (start) {
    const width = sheet.getMaxColumns();
    if (width < 7) sheet.insertColumnsAfter(width, 7 - width);
  }
  if (rows.length) {
    ensureRows_(sheet, first + head - 1);
    sheet.getRange(row + offset, 2, rows.length, 2).setNumberFormat('@');
    sheet.getRange(row + offset, 1, rows.length, 3).setValues(
      rows.map((body, i) => [after + offset + i + 1, id, literal_(body)]));
  }
  if (!done) {
    SpreadsheetApp.flush();
    return { ok: true, head: sync?.head ?? 0 };
  }
  if (start) sheet.getRange(1, 2, 1, 3).setNumberFormat('@');
  if (!staged_(sheet, row, after, head - after, id)) return STALE;
  SpreadsheetApp.flush();
  const { salt, check } = start || sync;
  const header = ['Mã phiên', literal_(epoch), literal_(salt), literal_(check), 1, first, head];
  // A crash can leave either header. Staging alone never authorizes a higher head.
  const next = { epoch, first, head };
  const previous = { epoch: sync?.epoch ?? null, first: sync?.head == null ? null : journal.first,
    head: sync?.head ?? null };
  props.setProperty(EPOCH_KEY, JSON.stringify({ ...previous, next }));
  try {
    sheet.getRange(1, 1, 1, 7).setValues([header]);
    SpreadsheetApp.flush();
    props.setProperty(EPOCH_KEY, JSON.stringify(next));
  } catch (error) {
    // A service can fail after applying the commit. Reading settles on the header that won.
    try { journal_(book, props); } catch (_) {}
    throw error;
  }
  if (start) {
    if (sync?.damaged) props.deleteProperty('sync:first');
    if (first > 2) {
      try { sheet.getRange(2, 1, first - 2, 3).clearContent(); } catch (_) {}
    }
  }
  return { ok: true, head };
}

function syncAction_(data, props) {
  const { action, epoch, after } = data;
  const book = SpreadsheetApp.openById(props.getProperty('book'));
  const journal = journal_(book, props);
  const { sheet, sync } = journal;
  if (action === 'syncInfo') {
    const backups = findSheet_(book, props, BACKUPS);
    return { ok: true, sync, hasData: hasData_(book, props), hasBackups: !!backups && backups.getLastRow() > 1,
      spreadsheetName: book.getName() };
  }
  if (action === 'syncStop') {
    if (!sync || epoch !== sync.epoch) return WRONG_EPOCH;
    if (sheet) book.deleteSheet(sheet);
    props.deleteProperty('sheet:' + SYNC);
    props.deleteProperty('sync:first');
    props.deleteProperty(EPOCH_KEY);
    SpreadsheetApp.flush();
    return { ok: true };
  }
  if (action !== 'syncPush' || data.start === undefined) {
    if (sync?.damaged) return SYNC_LAYOUT;
    if (!sync || epoch !== sync.epoch) return WRONG_EPOCH;
  }
  if (!Number.isSafeInteger(after) || after < 0) return { ok: false, code: 'data' };
  return action === 'syncPull' ? readPage_(journal, after) : appendJournal_(book, props, journal, data);
}

// A–E are a small index. Column F contains only encrypted base64, one part per row.
function backupAction_(data, props) {
  const invalid = { ok: false, code: 'data' };
  const { action, id, bytes, appVersion, index, chunk } = data;
  const encoded = n => 4 * Math.ceil(n / 3);
  const day = 24 * 60 * 60 * 1000;
  const now = Date.now();
  const validBytes = n => Number.isInteger(n) && n >= 62 && n <= 16 * 1024 * 1024;
  const validID = key => typeof key === 'string' &&
    /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i.test(key);
  const validVersion = v => typeof v === 'string' && v.length <= 20 && /^\d+(\.\d+)*$/.test(v);
  const validPart = (value, size, part) => {
    const left = encoded(size) - part * PART_SIZE;
    const padding = left > PART_SIZE ? 0 : (3 - size % 3) % 3;
    return typeof value === 'string' && value.length === Math.min(PART_SIZE, left) &&
      /^[A-Za-z0-9+/]+={0,2}$/.test(value) &&
      value.length - value.replace(/=+$/, '').length === padding;
  };
  if (!['save', 'list', 'read'].includes(action)) return invalid;
  if (action !== 'list' && (!validID(id) || !Number.isSafeInteger(index) || index < 0)) return invalid;
  if (action === 'save' && (!validBytes(bytes) || !validVersion(appVersion) ||
      !validPart(chunk, bytes, index))) return invalid;

  const book = SpreadsheetApp.openById(props.getProperty('book'));
  const list = (copies, hasBackups) => ({
    ok: true, spreadsheetName: book.getName(), copies, hasBackups, hasData: hasData_(book, props)
  });
  let sheet = findSheet_(book, props, BACKUPS);
  if (!sheet) {
    if (action === 'list') return list([], false);
    if (action !== 'save' || index !== 0) return invalid;
    sheet = ownedSheet_(book, props, BACKUPS);
  }
  if (action === 'save') {
    sheet.hideSheet();
    if (!sheet.getLastRow()) {
      sheet.getRange(1, 1, 1, 6).setValues([['Mã', 'Thời gian', 'Byte', 'Phiên bản', 'Phần', 'Dữ liệu']]);
    }
  }
  const count = sheet.getLastRow() - 1;
  const rows = count > 0 ? sheet.getRange(2, 1, count, 5).getValues() : [];
  const groups = new Map();
  rows.forEach(([key, date, size, version, part], i) => {
    if (!groups.has(key)) groups.set(key, {
      info: { id: key, date, bytes: size, appVersion: version }, parts: [],
      valid: validID(key) && validBytes(size) && Number.isSafeInteger(date) && date > 0 &&
        date <= now + day && validVersion(version)
    });
    const group = groups.get(key);
    if (!group.valid || group.info.bytes !== size || group.info.date !== date || group.info.appVersion !== version ||
        !Number.isInteger(part) || part < 0 || part >= Math.ceil(encoded(size) / PART_SIZE) ||
        group.parts[part]) group.valid = false;
    else group.parts[part] = i + 2;
  });
  const complete = g => g && g.valid && g.parts.filter(Boolean).length === Math.ceil(encoded(g.info.bytes) / PART_SIZE);
  // Check content only when ranking copies, not on each part of a large upload.
  // Read bounded ranges so seven large archives need not fit in memory at once.
  function usable() {
    for (let start = 0; start < rows.length; start += 64) {
      const chunks = sheet.getRange(start + 2, 6, Math.min(64, rows.length - start), 1).getValues();
      chunks.forEach(([value], offset) => {
        const [key, , size, , part] = rows[start + offset];
        const entry = groups.get(key);
        if (entry.valid && !validPart(value, size, part)) entry.valid = false;
      });
    }
    return [...groups.values()].filter(complete).map(g => g.info).sort((a, b) => b.date - a.date);
  }
  if (action === 'list') return list(usable().slice(0, 7), rows.length > 0);
  const group = groups.get(id);
  if (action === 'read') {
    if (!complete(group) || !group.parts[index]) return invalid;
    const value = sheet.getRange(group.parts[index], 6).getValues()[0][0];
    return validPart(value, group.info.bytes, index) ? { ok: true, chunk: value } : invalid;
  }

  // Append in order. Metadata and content are committed in the same range write.
  if (group ? !group.valid || group.info.bytes !== bytes || group.info.appVersion !== appVersion ||
      group.parts.filter(Boolean).length !== index || group.parts.length !== index : index !== 0) return invalid;
  let date = group ? group.info.date : now;
  if (!group) {
    const stale = new Set();
    for (const entry of groups.values()) {
      if (!entry.valid) continue;
      date = Math.max(date, entry.info.date + 1);
      // Allow another device a full day to finish. Never reclaim a complete index here.
      if (!complete(entry) && entry.info.date < now - day) stale.add(entry.info.id);
    }
    pruneBackups_(sheet, rows, stale);
  }
  const row = rows.length + 2;
  try {
    ensureRows_(sheet, row);
    sheet.getRange(row, 4).setNumberFormat('@');
    sheet.getRange(row, 6).setNumberFormat('@');
    sheet.getRange(row, 1, 1, 6).setValues([[id, date, bytes, appVersion, index, chunk]]);
    SpreadsheetApp.flush();
  } catch (_) {
    return { ok: false, code: 'full' };
  }
  if ((index + 1) * PART_SIZE >= encoded(bytes)) {
    rows.push([id, date, bytes, appVersion, index]);
    const entry = group || { valid: true, info: { id, date, bytes, appVersion }, parts: [] };
    entry.parts.push(row);
    groups.set(id, entry);
    const copies = usable();
    if (!complete(entry)) return invalid;
    pruneBackups_(sheet, rows, new Set(copies.slice(7).map(copy => copy.id)));
    SpreadsheetApp.flush();
  }
  return { ok: true };
}

function pruneBackups_(sheet, rows, remove) {
  if (!remove.size) return;
  for (let end = rows.length; end > 0;) {
    let start = end;
    while (start && remove.has(rows[start - 1][0])) start--;
    if (start < end) {
      sheet.deleteRows(start + 2, end - start);
      rows.splice(start, end - start);
    }
    end = start - 1;
  }
}
