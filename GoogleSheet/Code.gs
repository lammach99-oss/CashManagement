// Dán toàn bộ tệp vào Apps Script của bảng tính riêng của bạn.
const SETUP = 'Kết nối iPhone';
const LEDGER = 'Giao dịch';
const REPORT = 'Báo cáo';
const ASSETS = 'Tài sản';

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
      ['Trên iPhone, sao chép ô A2 rồi dán vào Sổ giao dịch → Báo cáo → Google Sheet.'],
      [url + '#' + token]
    ]);
    sheet.setColumnWidth(1, 640);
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
  return ContentService.createTextOutput(JSON.stringify(result)).setMimeType(ContentService.MimeType.JSON);
}

function doPost(event) {
  const lock = LockService.getScriptLock();
  if (!lock.tryLock(5000)) return json_({ ok: false, error: 'Đang đồng bộ. Hãy thử lại.' });
  try {
    const data = JSON.parse(event.postData.contents);
    const props = PropertiesService.getScriptProperties();
    if (!data.token || data.token !== props.getProperty('token')) {
      return json_({ ok: false, error: 'Mã kết nối không đúng.' });
    }
    if (![data.notices, data.assets, data.deletedIDs].every(Array.isArray) ||
        !data.notices.every(n => typeof n.id === 'string' && n.id && Number.isFinite(n.time) &&
          (n.status === 'Cần xem lại' || Number.isFinite(n.amount))) ||
        !data.assets.every(a => [a.amount, a.percent, a.updated].every(Number.isFinite))) {
      return json_({ ok: false, error: 'Dữ liệu không hợp lệ.' });
    }

    // Ứng dụng web không có bảng tính đang mở như khi chạy từ trình đơn.
    const book = SpreadsheetApp.openById(props.getProperty('book'));
    const ledger = ownedSheet_(book, props, LEDGER);
    updateLedger_(ledger, data.notices, data.deletedIDs);
    writeReport_(ownedSheet_(book, props, REPORT), ledgerRows_(ledger), book.getSpreadsheetTimeZone());
    if (data.assets.length) writeAssets_(ownedSheet_(book, props, ASSETS), data.assets);
    SpreadsheetApp.flush();
    const setup = findSheet_(book, props, SETUP);
    if (setup) {
      book.deleteSheet(setup);
      props.deleteProperty('sheet:' + SETUP);
    }
    return json_({ ok: true, spreadsheetName: book.getName() });
  } catch (_) {
    return json_({ ok: false, error: 'Không cập nhật được bảng tính.' });
  } finally {
    lock.releaseLock();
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

function ledgerRows_(sheet) {
  const count = sheet.getLastRow() - 1;
  return count > 0 ? sheet.getRange(2, 1, count, 8).getValues() : [];
}

function updateLedger_(sheet, notices, deletedIDs) {
  const header = ['Mã', 'Ngày giờ', 'Ngân hàng', 'Loại', 'Tiền vào', 'Tiền ra', 'Nội dung', 'Trạng thái'];
  sheet.getRange(1, 1, 1, 8).setValues([header]).setFontWeight('bold');
  sheet.setFrozenRows(1);
  sheet.hideColumns(1);
  sheet.setColumnWidth(2, 160);

  // Đọc lại mã sau mỗi lần người dùng sắp xếp. Xóa từ dưới lên để giữ đúng số dòng.
  const rows = ledgerRows_(sheet);
  const deleted = new Set(deletedIDs.filter(Boolean));
  for (let i = rows.length - 1; i >= 0; i--) {
    if (rows[i][0] && deleted.has(rows[i][0])) {
      sheet.deleteRow(i + 2);
      rows.splice(i, 1);
    }
  }

  const updates = new Map();
  for (const notice of notices) {
    if (!notice.id || deleted.has(notice.id)) continue;
    const incoming = notice.direction === 'incoming';
    const outgoing = notice.direction === 'outgoing';
    const amount = notice.status === 'Cần xem lại' ? '' : (notice.amount ?? '');
    updates.set(notice.id, [
      literal_(notice.id), new Date(notice.time), literal_(notice.bank),
      incoming ? 'Tiền vào' : outgoing ? 'Tiền ra' : '',
      incoming ? amount : '', outgoing ? amount : '',
      notice.status === 'Cần xem lại' ? '' : literal_(notice.memo), literal_(notice.status)
    ]);
  }

  // Chỉ ghi từng nhóm dòng liên tiếp thuộc ứng dụng, không đụng tới cột từ I trở đi.
  const changes = rows.map(row => {
    const value = updates.get(row[0]);
    updates.delete(row[0]);
    return value;
  }).concat(Array.from(updates.values()));
  ensureRows_(sheet, changes.length + 1);
  for (let i = 0; i < changes.length;) {
    if (!changes[i]) {
      i++;
      continue;
    }
    const start = i;
    while (i < changes.length && changes[i]) i++;
    const count = i - start;
    sheet.getRange(start + 2, 1, count, 8).setValues(changes.slice(start, i));
    sheet.getRange(start + 2, 2, count, 1).setNumberFormat('dd/MM/yyyy HH:mm:ss');
    sheet.getRange(start + 2, 5, count, 2).setNumberFormat('#,##0');
  }
}

function writeAssets_(sheet, assets) {
  const rows = assets.map(a => [literal_(a.name), a.amount, a.percent / 100, new Date(a.updated)]);
  const total = assets.reduce((sum, a) => sum + a.amount, 0);
  rows.push(['Tổng', total, total > 0 ? 1 : 0, '']);
  sheet.clearContents();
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

function writeReport_(sheet, rows, zone) {
  const months = new Map();
  const quarters = new Map();
  const years = new Map();
  function add(table, key, incoming, outgoing) {
    const pair = table.get(key) || [0, 0];
    if (typeof incoming === 'number') pair[0] += incoming;
    if (typeof outgoing === 'number') pair[1] += outgoing;
    table.set(key, pair);
  }

  // Tính cả các giao dịch cũ còn trên bảng tính khi cài lại ứng dụng.
  for (const [, date, , , incoming, outgoing, , status] of rows) {
    if (status !== 'Đã tính' || !(date instanceof Date)) continue;
    const key = Utilities.formatDate(date, zone, 'yyyy-MM');
    const year = key.slice(0, 4);
    add(months, key, incoming, outgoing);
    add(quarters, year + '-Q' + Math.ceil(Number(key.slice(5)) / 3), incoming, outgoing);
    add(years, year, incoming, outgoing);
  }

  sheet.clearContents();
  ensureRows_(sheet, Math.max(13, months.size + 1));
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
    sheet.getRange(2, column, values.length, 3).setNumberFormat('#,##0');
    sheet.getRange(2, column, values.length, 4).setValues(values);
  }
  writeTable(1, 'Tháng', months);
  writeTable(6, 'Quý', quarters);
  writeTable(11, 'Năm', years);

  // Vùng nguồn cố định giúp biểu đồ tự cập nhật, kể cả tháng không có giao dịch.
  const [year, month] = Utilities.formatDate(new Date(), zone, 'yyyy-MM').split('-').map(Number);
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
      .addRange(source).setNumHeaders(1).setPosition(15, 16, 0, 0)
      .setOption('title', 'Dòng tiền 12 tháng gần nhất').build();
    sheet.insertChart(chart);
  }
}
