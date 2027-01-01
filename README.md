# Sổ giao dịch

Ứng dụng iPhone và iPad lưu thông báo giao dịch vào máy. Techcombank lấy số tiền và chiều giao dịch từ tiêu đề. Với MoMo, ứng dụng đọc cả tiêu đề và nội dung để ghi nhận các khoản chuyển tiền, nhận tiền, nạp tiền và thanh toán. Thông báo chưa đọc được sẽ vào mục **Cần xem lại**. Hai thông báo giống nhau trong vòng 10 phút chỉ được đánh dấu **Có thể trùng** khi đọc được số dư. Cả hai bản ghi đều được giữ.

## Tài sản

Chọn từng loại tài sản để nhập số tiền hiện có, cộng thêm hoặc trừ đi một khoản. Số dư Techcombank tự cập nhật theo thông báo mới nhất của từng tài khoản. Nếu bạn nhập số dư bằng tay, ứng dụng dùng số đó cho đến khi nhận được thông báo mới có số dư. Kho dữ liệu trên iPhone không nằm trong bản sao lưu hệ thống. Bạn có thể ghi dữ liệu sang Google Sheet và dùng chung giữa iPhone và iPad qua bảng tính đó.

### Giá vàng và tiền mã hóa

Trên thẻ **Vàng** hoặc **Crypto**, chọn **Số lượng** để nhập số chỉ hoặc số coin đang giữ. Dùng dấu phẩy cho phần thập phân, ví dụ `0,02` BTC. `1.000` là một nghìn. Khi chuyển về nhập tiền, ứng dụng giữ giá trị gần nhất. Nhập số tiền mới, cộng hoặc trừ sẽ bỏ số lượng đã lưu.

- **Vàng** dùng giá mua vào theo lượng từ [vang.today](https://www.vang.today/). Một lượng bằng 10 chỉ. Ứng dụng ưu tiên vàng miếng SJC. Nếu hôm nay và hai ngày trước theo giờ Việt Nam đều thiếu giá SJC hợp lệ, ứng dụng dùng giá nhẫn 9999 khi có giá mới hơn. Mỗi lần cập nhật lấy 30 ngày gần nhất của cả hai loại. Lịch sử cũ hơn vẫn nằm trên iPhone.
- **Crypto** dùng giá VND từ [CoinGecko](https://www.coingecko.com/vi). Ứng dụng chỉ hỏi giá các mã đang giữ. Nếu chưa từng có giá cho một mã, thẻ chưa tính vào tổng tài sản. Ngày cập nhật của thẻ là thời điểm cũ nhất trong các giá dùng để tính tiền.

Khi ứng dụng đang mở, giá vàng và giá coin tự cập nhật khoảng 10 phút một lần, còn các mã coin chưa có giá được tra cứu ngay sau khi đồng bộ. Bạn cũng có thể tự làm mới. Khi mất mạng, ứng dụng giữ giá cũ và ngày báo giá. Tổng trên mỗi thẻ được làm tròn xuống đến đồng. **Giá chỉ để tham khảo**, giá giao dịch thực tế có thể khác.

Ứng dụng chỉ gửi mã loại vàng và mã coin cho nguồn giá. Số lượng, số tiền và mã định danh cá nhân không được gửi cho các nguồn này. Nếu bật Google Sheet, ứng dụng gửi sổ mua bán vàng nhưng không gửi danh sách coin và số lượng coin.

## Báo cáo và Google Sheet

Mở **Báo cáo** để xem tiền vào, tiền ra và chênh lệch theo tháng, quý hoặc năm. Giao dịch **Cần xem lại**, **Có thể trùng** và **Chuyển giữa các thẻ** không tính vào tổng. Tiền hoàn (danh mục **Hoàn tiền**, hoặc tiền vào chưa phân loại trên thẻ tín dụng) trừ vào chi tiêu thay vì tính là thu nhập. Kỳ đang chạy được so với cùng số ngày của kỳ trước.

- **Ngân sách** đặt mức chi hằng tháng cho tổng chi hoặc từng danh mục. Ứng dụng nhắc một lần khi đạt 80% và một lần khi vượt.
- **Biến động** ngay dưới tổng tài sản mở biểu đồ tài sản cộng tiền cho vay, trừ khoản nợ. Ứng dụng ghi một mốc mỗi ngày có mở hoặc có giao dịch.

1. Trên máy tính, tạo một bảng tính Google riêng tư. Chọn **Tiện ích mở rộng → Apps Script**, thay nội dung tệp bằng toàn bộ [Code.gs](GoogleSheet/Code.gs), lưu rồi tải lại bảng tính.
2. Trong Apps Script, chọn **Triển khai → Tùy chọn triển khai mới → Chọn loại → Ứng dụng web**. Chọn **Thực thi với tư cách: Tôi** và **Người có quyền truy cập: Bất kỳ ai**. Bấm **Triển khai**, chọn tài khoản, xem và chấp thuận màn hình cấp quyền. Sao chép URL ứng dụng web kết thúc bằng `/exec`. Tài khoản Google công ty có thể cấm **Bất kỳ ai**.
3. Trong bảng tính, chọn **Sổ giao dịch → Kết nối iPhone**, dán URL và xác nhận. Trên iPhone, mở cùng bảng tính, sao chép cả ô **A2** của trang **Kết nối iPhone**. Trong ứng dụng, vào **Cài đặt → Google Sheet**, dán mã và kết nối. Trang chứa mã tự xóa sau lần đồng bộ đầu tiên thành công.
4. Giữ bí mật mã và bảng tính. Nếu lộ mã, chọn **Sổ giao dịch → Tạo mã mới** rồi kết nối lại. Để dừng gửi, chọn **Ngắt kết nối** trong màn hình Google Sheet trên iPhone. Dữ liệu đã gửi vẫn còn trong bảng tính.

Trên trang **Giao dịch**, giữ nguyên vị trí và tiêu đề các cột **A–I**, kể cả cột A ẩn chứa mã giao dịch. Nếu tiêu đề thay đổi, ứng dụng dừng đồng bộ trước khi ghi dữ liệu. Bạn có thể dùng các cột **từ J trở đi** để ghi chú hoặc đặt công thức. Khi xóa một giao dịch trong ứng dụng, lần đồng bộ tiếp theo sẽ xóa cả dòng nếu các ô từ J trở đi đều trống. Nếu có dữ liệu hoặc công thức ở đó, ứng dụng chỉ xóa nội dung A–I. Ứng dụng bỏ qua các dòng không có mã và chỉ tính mỗi mã một lần trong báo cáo.

Mỗi lần đồng bộ, iPhone gửi lại toàn bộ giao dịch với mã ngẫu nhiên, thời gian, ngân hàng, chiều, số tiền, nội dung, trạng thái và danh mục. Trang **Báo cáo** thống kê chi theo danh mục trong tháng và năm hiện tại. Ứng dụng loại bỏ các trường tài khoản và số dư trong nội dung, đồng thời che dãy từ 9 chữ số trở lên (chỉ giữ 4 số cuối). Dòng **Cần xem lại** không gửi số tiền và nội dung. Ứng dụng không gửi tiêu đề, phụ đề hay thân thông báo gốc. Báo cáo và biểu đồ dùng múi giờ do iPhone gửi, hoặc múi giờ của bảng tính nếu múi giờ gửi lên bị thiếu hoặc không hợp lệ.

Ứng dụng gửi tên, số tiền, tỷ lệ và lúc cập nhật của từng tài sản đã có số tiền, kể cả số dư Techcombank đang hiện trong ứng dụng. Khi ví hoàn toàn trống, trang **Tài sản** giữ dữ liệu của lần cập nhật trước.

Ứng dụng cũng ghi trang **Vàng** (từng lần mua bán, giá vốn, lãi lỗ) và trang **Tín dụng** (tên khoản, số tiền còn lại, hạn mức, hạn trả).

## Dùng chung iPhone và iPad

Cần `Code.gs` phiên bản 4. Nếu đã nối từ trước, dán tệp mới rồi chọn **Triển khai → Quản lý triển khai → sửa → Phiên bản mới**.

1. Trên máy đang giữ dữ liệu, vào **Cài đặt → Đồng bộ thiết bị**, đặt mật khẩu riêng ít nhất 8 ký tự và bật.
2. Trên máy kia, kết nối cùng Google Sheet, mở **Đồng bộ thiết bị** và nhập mật khẩu để tham gia. Máy này nhận toàn bộ dữ liệu có sẵn. Hai sổ đã có dữ liệu không được gộp vào nhau.

- Thay đổi được mã hóa trên máy rồi ghi nối tiếp vào trang ẩn **Đồng bộ**. Trang này chứa cả thông báo gốc ở dạng mã hóa. Đừng sửa hoặc xóa trang.
- Máy còn lại cập nhật khi mở ứng dụng và khoảng 60 giây một lần khi đang mở. Trong lúc bạn mở form nhập hoặc sửa, ứng dụng chờ form đóng rồi mới gộp.
- Khoản nhập ở hai máy khi mất mạng đều được giữ. Nếu hai máy cùng sửa một trường, giá trị gửi lên sau được giữ.
- Nếu hai máy cùng trừ quá số tiền trên một thẻ, ứng dụng giữ cả hai khoản và hiện cảnh báo.
- Sửa trực tiếp trong Google Sheet không quay ngược về ứng dụng. Khi đồng bộ đang bật, các dòng tự gõ trong trang của ứng dụng có thể bị xóa.
- Quên mật khẩu thì không đọc lại được phiên cũ. Dữ liệu trên máy vẫn còn, và **Dùng dữ liệu của máy này** tạo phiên mới.
- Khôi phục bản sao lưu cần tắt đồng bộ trên máy đó trước.

## Tiện ích Nhập nhanh

Trên Màn hình chính, nhấn giữ chỗ trống, chọn Sửa → Thêm tiện ích → Sổ giao dịch → Nhập nhanh. Chạm vào một trong sáu danh mục chi, chọn Thu nhập để ghi khoản thu hoặc chọn Khác để mở biểu mẫu trống. Tiện ích không đọc dữ liệu giao dịch. Ứng dụng chỉ ghi giao dịch khi bạn chọn Lưu.

## Tự động

- **Khoản lặp lại** (trong **Cài đặt**) nhắc lúc 8 giờ sáng ngày đến hạn và ngày hôm sau. Khoản đến hạn nằm ở **Chờ ghi** cho đến khi bạn chọn **Ghi** hoặc **Bỏ qua tháng này**. Ứng dụng không tự ghi.
- **Danh mục tự xếp**: khi bạn chọn danh mục cho một thông báo ngân hàng, ứng dụng hỏi có tự xếp các giao dịch giống vậy về sau hay không.
- **Có thể thiếu giao dịch**: khi số dư giữa hai thông báo Techcombank không khớp, ứng dụng báo phần lệch. **Ghi nhận** chỉ thêm vào lịch sử, không đổi số dư.
- **Lời nhắc**: hạn trả nợ, chữ ký ứng dụng sắp hết hạn và tổng kết lúc 8 giờ sáng ngày 1. Lời nhắc không ghi số tiền.

## Sao lưu và khôi phục

Vào **Tài sản → Cài đặt → Sao lưu** để đặt mật khẩu. Bản sao lưu được mã hóa trên iPhone trước khi lưu vào một trang ẩn trong Google Sheet hoặc xuất ra file. Quên mật khẩu thì không mở lại được. Khi nối một Google Sheet đã có dữ liệu, ứng dụng hỏi bạn muốn khôi phục hay bắt đầu mới trước khi ghi bất cứ thứ gì lên đó.

iPhone lưu và gửi lại mã các giao dịch đã xóa mỗi lần đồng bộ, kể cả khi chuyển sang bảng tính khác. Sau khi cài lại ứng dụng, bạn cần kết nối lại. Các dòng cũ vẫn còn trên bảng tính và không được tải về máy.

## Tạo IPA, chụp màn hình và cài trên Windows

1. Trong kho GitHub, mở **Actions → Cash Management → Run workflow**. Chọn nhánh và chọn `target` rồi chạy. Mặc định `both` tạo cả IPA và ảnh chụp màn hình. Chọn `screenshots` để chỉ chạy trình mô phỏng hoặc `ipa` để chỉ tạo IPA. Mỗi lần push hoặc mở pull request chỉ chạy kiểm thử CashCore và Google Sheet trên Linux.
2. Sau khi cả hai bộ kiểm thử đều đạt, các job đã chọn chạy trên macOS với Xcode 27.2. Nếu GitHub hết máy loại này, chọn `runner` là `macos-26` để dùng Xcode 26.6. Tải kết quả trong mục **Artifacts** của lần chạy (lưu 14 ngày).
   - **CashManagement-screenshots-light**, **-variants** và **-ipad** gồm ảnh PNG với dữ liệu giả: iPhone nền sáng, iPhone nền tối và cỡ chữ lớn, iPad. Job **checks** thử nâng kho dữ liệu cũ và cho hai máy giả lập đồng bộ với nhau, không tạo ảnh. Nếu một job bị lỗi, bạn vẫn có thể tải những ảnh đã chụp được.
   - **CashManagement-unsigned** chứa bản Release chưa ký. Giải nén ZIP để lấy `CashManagement-unsigned.ipa`.
3. Kết nối iPhone với Windows, tin cậy máy tính, rồi mở Sideloadly. Chọn iPhone, kéo IPA vào, nhập Apple ID của bạn và chọn **Start**. IPA cần được ký trước khi chạy.
4. Nếu iOS yêu cầu, tin cậy hồ sơ nhà phát triển trong **Cài đặt → Cài đặt chung → VPN & Quản lý thiết bị** và bật **Chế độ nhà phát triển**. Mở **Sổ giao dịch** một lần.
5. Với Apple ID miễn phí, chữ ký có hạn 7 ngày trên từng máy và chỉ dùng được cho tối đa 3 thiết bị. Ký lại và cài đè bằng cùng Apple ID và cùng mã định danh ứng dụng mà Sideloadly đã dùng lần đầu. **Đừng xóa ứng dụng khi ký lại** vì thao tác đó xóa cả dữ liệu.

## Nối Phím tắt trên iOS 27

1. Nếu đã tạo một phím tắt riêng cho mỗi ngân hàng, bạn có thể giữ nguyên các phím tắt đó. Tạo một ghi chú dự phòng trong thư mục **Trên iPhone**. Tạo một phím tắt mới, thêm tác vụ **Khi tôi nhận được thông báo từ** trong nhóm **Tự động hóa** và chỉ chọn Techcombank. Nếu có tùy chọn hỏi trước khi chạy, hãy tắt nó.
2. Giữ tác vụ **nối vào Ghi chú** ở **trước** tác vụ của ứng dụng. Nối tiêu đề, phụ đề và nội dung vào ghi chú cục bộ. Chạy thử khi máy đang mở khóa để cấp các quyền Phím tắt yêu cầu.
3. Tìm **Ghi thông báo giao dịch**. Đặt **Nguồn** cố định thành **Techcombank**. Gán **Tiêu đề**, **Phụ đề**, **Nội dung** từ thông báo kích hoạt ban đầu. Cả ba trường đều có thể trống. Nếu thiếu tiêu đề, ứng dụng vẫn lưu thông báo gốc và đánh dấu **Cần xem lại**. Tránh chọn nhầm kết quả của tác vụ Ghi chú.
4. Tạo tự động hóa riêng cho MoMo, chọn ứng dụng kích hoạt MoMo và nguồn **MoMo**.
5. Mở từng phím tắt, chọn **Edit** (Sửa), nhấn nút **Info** (ⓘ), rồi chọn **Privacy** (Quyền riêng tư). Bật **Allow Running When Locked**. Tên các mục tiếng Việt có thể khác.

Trong hướng dẫn về Phím tắt, Apple chưa liệt kê **Thông báo** trong nhóm trình kích hoạt được xác nhận có thể chạy mà không cần hỏi. Hãy dùng phép thử khi khóa máy dưới đây để xác định liệu tự động hóa có chạy mà không cần xác nhận trên iPhone của bạn hay không.

## Kiểm tra khi khóa máy

- Trước tiên, tạo phím tắt thử với dữ liệu giả. Chọn nguồn Techcombank, tiêu đề `+ VND 5,000`, phụ đề trống và nội dung `Số dư: VND 15,000`. Chạy hai lần trong 10 phút. Danh sách phải hiện hai dòng +5.000 VND, dòng mới đánh dấu **Có thể trùng**.
- Sau khi khởi động lại iPhone, mở khóa ít nhất một lần rồi khóa màn hình. Chờ thông báo ngân hàng khi máy vẫn khóa. Giữ máy khóa thêm hai phút rồi ghi lại giờ mở khóa. Trong **Sổ giao dịch**, giờ của dòng mới là lúc tác vụ chạy và phải sớm hơn giờ mở khóa. Đối chiếu các trường gốc với bản dự phòng. Nếu giờ ghi trùng lúc mở khóa hoặc máy yêu cầu xác nhận thì phép thử chưa đạt.
- Nếu thiếu bản ghi, kiểm tra ghi chú dự phòng và lỗi tự động hóa để xác định tác vụ nào bị dừng. Nếu đã lưu bản gốc nhưng chưa phân tích xong, mở **Chi tiết → Phân tích lại**.

Ứng dụng không gửi phân tích sử dụng. Đồng bộ sang Google Sheet chỉ hoạt động khi bạn kết nối. Bản gốc có thể chứa số tài khoản đầy đủ, số điện thoại và mã giao dịch. **Không commit thông báo thật**, ảnh chụp hoặc bản xuất dữ liệu lên Git.
