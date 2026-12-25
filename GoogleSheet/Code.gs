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
      if (['syncInfo', 'syncStart', 'syncPull', 'syncPush', 'syncStop'].includes(data.action)) {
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
    const { sync } = history_(book, props);
    if (sync) {
      if (data.sync?.epoch !== sync.epoch) {
        return json_({ ok: false, code: 'syncOn', error: 'Hãy kết nối thiết bị này với phiên đồng bộ hiện tại.' });
      }
      if (data.sync.cursor !== sync.head) return json_(STALE);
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
    updateLedger_(ledger, data.notices, data.deletedIDs);
    const zone = reportZone_(data.timeZone, book.getSpreadsheetTimeZone());
    const reportRows = managedRows_(ledger, header.length);
    checkHeader_(ledger, header);
    writeReport_(ownedSheet_(book, props, REPORT), reportRows, zone);
    if (data.assets.length) writeAssets_(ownedSheet_(book, props, ASSETS), data.assets);
    if (data.credits && (data.credits.length || creditSheet)) {
      writeCredits_(creditSheet || ownedSheet_(book, props, CREDITS), data.credits, zone, book.getSpreadsheetTimeZone(), creditBlank);
    }
    if (data.gold && (data.gold.trades.length || goldSheet)) {
      writeGold_(goldSheet || ownedSheet_(book, props, GOLD), data.gold, book.getSpreadsheetTimeZone(), goldLayout, goldBlank);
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

function updateLedger_(sheet, notices, deletedIDs) {
  let rows = managedRows_(sheet, LEDGER_HEADER.length);
  const deleted = new Set(deletedIDs.filter(Boolean));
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

function writeGold_(sheet, gold, zone, layout, blank) {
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
  const deleted = new Set(gold.deletedIDs);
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

function validRecord_(name, body) {
  return typeof name === 'string' && /^[\w-]{43}$/.test(name) &&
    typeof body === 'string' && body.length > 0 && body.length <= PART_SIZE && !body.startsWith("'");
}

function history_(book, props) {
  const sheet = findSheet_(book, props, SYNC);
  if (!sheet) return { sync: null };
  const last = sheet.getLastRow();
  if (!last || sheet.getLastColumn() !== 5) throw SYNC_LAYOUT;
  const range = sheet.getRange(1, 1, last, 5);
  const rows = range.getValues();
  if (range.getFormulas().some(line => line.some(Boolean))) throw SYNC_LAYOUT;
  if (last !== sheet.getLastRow()) throw BUSY;
  const header = rows.shift();
  const [label, epoch, salt, check, format] = header.map(cellValue_);
  if (label !== 'Mã phiên' || format !== 1 || !validSession_(epoch, salt, check)) throw SYNC_LAYOUT;

  const positions = new Map(), sequences = new Set();
  let head = 0;
  rows.forEach(([raw, seq, body, d, e], i) => {
    const name = cellValue_(raw);
    if (!validRecord_(name, cellValue_(body)) || positions.has(name) || d !== '' || e !== '' ||
        !Number.isSafeInteger(seq) || seq <= 0 || sequences.has(seq)) throw SYNC_LAYOUT;
    positions.set(name, i);
    sequences.add(seq);
    head = Math.max(head, seq);
  });
  return { sheet, header, rows, positions, sync: { epoch, salt, check, format, head, count: rows.length } };
}

function pull_(rows, after, head) {
  const page = [];
  let size = 0;
  rows.sort((a, b) => a[1] - b[1]);
  for (const [name, seq, raw] of rows) {
    if (seq <= after) continue;
    const body = cellValue_(raw);
    size += body.length;
    if (page.length && size > PAGE_SIZE) return { ok: true, head, more: true, rows: page };
    page.push([cellValue_(name), seq, body]);
  }
  return { ok: true, head, more: false, rows: page };
}

// For scattered edits, bridge gaps between runs with at most one extra page of unchanged bodies per write.
function batchEdits_(changes, rows) {
  const runs = [];
  writeRuns_(changes, (start, values) => runs.push([start, start + values.length]));
  if (runs.length <= 2) return;
  let extra = 0;
  for (let i = 1; i < runs.length; i++) {
    const start = runs[i - 1][1], end = runs[i][0];
    for (let j = start; j < end; j++) extra += rows[j][2].length;
    if (extra > PAGE_SIZE) {
      extra = 0;
      continue;
    }
    for (let j = start; j < end; j++) {
      const [name, seq, body] = rows[j];
      changes[j] = [literal_(cellValue_(name)), seq, literal_(cellValue_(body))];
    }
  }
}

function push_({ sheet, header, rows, positions, sync }, batch) {
  const invalid = { ok: false, code: 'data' };
  if (!Array.isArray(batch) || batch.length > 1000 || !Number.isSafeInteger(sync.head + batch.length)) return invalid;
  const seen = new Set(), changes = new Array(rows.length);
  let head = sync.head, size = 0;
  for (const pair of batch) {
    if (!Array.isArray(pair) || pair.length !== 2) return invalid;
    const [name, body] = pair;
    if (!validRecord_(name, body) || seen.has(name)) return invalid;
    seen.add(name);
    size += body.length;
    if (size > PAGE_SIZE) return invalid;
    // Assign sequences in request order before grouping writes by physical row.
    changes[positions.get(name) ?? changes.length] = [literal_(name), ++head, literal_(body)];
  }

  batchEdits_(changes, rows);
  ensureRows_(sheet, changes.length + 1);
  function write(start, values) {
    const row = start + 2, count = values.length;
    sheet.getRange(row, 1, count, 1).setNumberFormat('@');
    sheet.getRange(row, 3, count, 1).setNumberFormat('@');
    const range = sheet.getRange(row, 1, count, 3);
    const current = range.getValues();
    if (current.some((line, i) => line.some((cell, j) => cell !== (rows[start + i]?.[j] ?? '')))) throw BUSY;
    if (sheet.getLastRow() !== rows.length + 1 || sheet.getLastColumn() !== 5) throw BUSY;
    checkHeader_(sheet, header);
    range.setValues(values);
  }
  try {
    writeRuns_(changes, write);
  } finally {
    // Make even a partial push visible before another caller acquires the lock.
    SpreadsheetApp.flush();
  }
  return { ok: true, head };
}

// The app asks every minute while it is open. Answer "nothing new" without reading every body.
function upToDate_(sheet, epoch, after) {
  const last = sheet ? sheet.getLastRow() : 0;
  if (!last || !Number.isSafeInteger(after) || after < 0) return false;
  const [header] = sheet.getRange(1, 1, 1, 5).getValues();
  if (header[0] !== 'Mã phiên' || cellValue_(header[1]) !== epoch || header[4] !== 1) return false;
  const seqs = last > 1 ? sheet.getRange(2, 2, last - 1, 1).getValues() : [];
  return seqs.every(([seq]) => Number.isSafeInteger(seq) && seq > 0 && seq <= after) &&
    (seqs.some(([seq]) => seq === after) || (!seqs.length && after === 0));
}

function syncAction_(data, props) {
  const invalid = { ok: false, code: 'data' };
  const { action, epoch, salt, check, replacing } = data;
  const book = SpreadsheetApp.openById(props.getProperty('book'));
  if (action === 'syncPull' && upToDate_(findSheet_(book, props, SYNC), epoch, data.after)) {
    return { ok: true, head: data.after, more: false, rows: [], landed: false };
  }
  const history = history_(book, props);
  const { sheet, sync } = history;
  if (action === 'syncInfo') {
    const backups = findSheet_(book, props, BACKUPS);
    return { ok: true, sync, hasData: hasData_(book, props), hasBackups: !!backups && backups.getLastRow() > 1,
      spreadsheetName: book.getName() };
  }
  if (action === 'syncStart') {
    if (!validSession_(epoch, salt, check) || (replacing !== null && !validEpoch_(replacing))) return invalid;
    if (replacing !== (sync && sync.epoch)) return STALE;
    if (epoch === replacing) return invalid;
    const tab = ownedSheet_(book, props, SYNC);
    tab.hideSheet();
    tab.getRange(1, 2, 1, 3).setNumberFormat('@');
    // Replace the header and erase old records in the same range write.
    const values = [['Mã phiên', literal_(epoch), literal_(salt), literal_(check), 1]];
    if (sync) {
      for (let i = 0; i < sync.count; i++) values.push(['', '', '', '', '']);
      checkHeader_(tab, history.header);
    }
    if (tab.getLastRow() !== (sync ? sync.count + 1 : 0)) throw BUSY;
    tab.getRange(1, 1, values.length, 5).setValues(values);
    props.deleteProperty('sync:landed');
    SpreadsheetApp.flush();
    return { ok: true };
  }
  if (!sync || epoch !== sync.epoch) return WRONG_EPOCH;
  if (action === 'syncStop') {
    book.deleteSheet(sheet);
    props.deleteProperty('sheet:' + SYNC);
    props.deleteProperty('sync:landed');
    SpreadsheetApp.flush();
    return { ok: true };
  }
  if (!Number.isSafeInteger(data.after) || data.after < 0) return invalid;
  // The reply to an accepted upload can get lost. The app then asks whether it landed.
  const landed = JSON.parse(props.getProperty('sync:landed') || '[]');
  if (action === 'syncPull') {
    return { ...pull_(history.rows, data.after, sync.head), landed: landed.includes(data.sent) };
  }
  if (typeof data.id !== 'string' || !/^[\w-]{36}$/.test(data.id)) return invalid;
  if (data.after !== sync.head) return STALE;
  const reply = push_(history, data.rows);
  if (reply.ok) props.setProperty('sync:landed', JSON.stringify([data.id, ...landed].slice(0, 50)));
  return reply;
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
