#include "clipboard_writer.h"

#include <windows.h>

#include <chrono>
#include <cstdio>
#include <string>
#include <thread>
#include <vector>

namespace {

constexpr char kChannelName[] = "notemark/clipboard";

// CF_HTML 头部里每个偏移量固定占 10 位十进制，长度因此恒定：读取方按头部
// 声明的字节偏移去切片，位数一变偏移就全错。
constexpr int kOffsetDigits = 10;

std::string FormatOffset(size_t value) {
  char buffer[kOffsetDigits + 1];
  std::snprintf(buffer, sizeof(buffer), "%010zu", value);
  return std::string(buffer, kOffsetDigits);
}

// 构造 Windows 的 "HTML Format"（CF_HTML）载荷。
//
// 只写裸 HTML 字符串到 "HTML Format" 里，读取方按 CF_HTML 解析时会因为缺少
// 头部而整块放弃；Word、浏览器等粘贴目标只认带完整头部的 CF_HTML。
std::string BuildCfHtml(const std::string& html) {
  const std::string prefix = "<html><body><!--StartFragment-->";
  const std::string suffix = "<!--EndFragment--></body></html>";

  // 头部各行长度固定：先按占位符算出总长，再回填真实偏移。
  const std::string placeholder =
      std::string("Version:0.9\r\n") + "StartHTML:" +
      FormatOffset(0) + "\r\n" + "EndHTML:" + FormatOffset(0) + "\r\n" +
      "StartFragment:" + FormatOffset(0) + "\r\n" + "EndFragment:" +
      FormatOffset(0) + "\r\n";

  const size_t start_html = placeholder.size();
  const size_t start_fragment = start_html + prefix.size();
  const size_t end_fragment = start_fragment + html.size();
  const size_t end_html = end_fragment + suffix.size();

  std::string header = std::string("Version:0.9\r\n") + "StartHTML:" +
                       FormatOffset(start_html) + "\r\n" + "EndHTML:" +
                       FormatOffset(end_html) + "\r\n" + "StartFragment:" +
                       FormatOffset(start_fragment) + "\r\n" +
                       "EndFragment:" + FormatOffset(end_fragment) + "\r\n";

  std::string payload;
  payload.reserve(end_html + 1);
  payload += header;
  payload += prefix;
  payload += html;
  payload += suffix;
  // CF_HTML 允许、也常见以单个 NUL 结尾。
  payload.push_back('\0');
  return payload;
}

// 把一段 UTF-8 字节放进可交给剪贴板的全局内存。
//
// 失败返回 nullptr；成功时内存所有权交给系统，调用方不得再释放。
HGLOBAL AllocGlobal(const std::string& bytes) {
  HGLOBAL memory = ::GlobalAlloc(GMEM_MOVEABLE, bytes.size());
  if (memory == nullptr) {
    return nullptr;
  }
  void* locked = ::GlobalLock(memory);
  if (locked == nullptr) {
    ::GlobalFree(memory);
    return nullptr;
  }
  std::memcpy(locked, bytes.data(), bytes.size());
  ::GlobalUnlock(memory);
  return memory;
}

// UTF-8 → UTF-16（含结尾 NUL），供 CF_UNICODETEXT 使用。
std::wstring ToUtf16(const std::string& utf8) {
  if (utf8.empty()) {
    return std::wstring();
  }
  const int length = ::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                           utf8.data(),
                                           static_cast<int>(utf8.size()),
                                           nullptr, 0);
  if (length <= 0) {
    return std::wstring();
  }
  std::wstring result(static_cast<size_t>(length), L'\0');
  ::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(),
                        static_cast<int>(utf8.size()), result.data(), length);
  return result;
}

}  // namespace

ClipboardWriter::ClipboardWriter(flutter::BinaryMessenger* messenger, HWND owner)
    : owner_(owner) {
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, kChannelName,
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) { HandleMethodCall(call, std::move(result)); });
}

ClipboardWriter::~ClipboardWriter() = default;

void ClipboardWriter::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (call.method_name() != "write") {
    result->NotImplemented();
    return;
  }
  const auto* arguments =
      std::get_if<flutter::EncodableMap>(call.arguments());
  if (arguments == nullptr) {
    result->Error("bad_args", "arguments must be a map");
    return;
  }
  std::string text;
  std::string html;
  const auto text_it = arguments->find(flutter::EncodableValue("text"));
  if (text_it != arguments->end()) {
    if (const auto* value = std::get_if<std::string>(&text_it->second)) {
      text = *value;
    }
  }
  const auto html_it = arguments->find(flutter::EncodableValue("html"));
  if (html_it != arguments->end()) {
    if (const auto* value = std::get_if<std::string>(&html_it->second)) {
      html = *value;
    }
  }
  if (text.empty() && html.empty()) {
    result->Error("empty", "nothing to write");
    return;
  }
  if (Write(text, html)) {
    result->Success();
  } else {
    result->Error("clipboard_busy", "unable to open clipboard");
  }
}

bool ClipboardWriter::Write(const std::string& text, const std::string& html) {
  // 读取方读完剪贴板之前会短暂持有它，此时 OpenClipboard 直接失败。
  // 立刻放弃会丢掉这一次复制，粘贴时粘到旧内容；短暂重试几次再认输。
  bool opened = false;
  for (int attempt = 0; attempt < 6; attempt++) {
    // EmptyClipboard 要将所有权交给有效窗口，后续才能写入多种格式。
    if (::OpenClipboard(owner_)) {
      opened = true;
      break;
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(4));
  }
  if (!opened) {
    return false;
  }

  bool ok = false;
  if (::EmptyClipboard()) {
    ok = true;
    if (!text.empty()) {
      const std::wstring wide = ToUtf16(text);
      if (!wide.empty()) {
        // 复制一份含结尾 NUL 的宽字符缓冲。
        std::string bytes((wide.size() + 1) * sizeof(wchar_t), '\0');
        std::memcpy(bytes.data(), wide.data(), wide.size() * sizeof(wchar_t));
        HGLOBAL memory = AllocGlobal(bytes);
        if (memory != nullptr) {
          if (::SetClipboardData(CF_UNICODETEXT, memory) == nullptr) {
            ::GlobalFree(memory);
            ok = false;
          }
        } else {
          ok = false;
        }
      }
    }
    if (ok && !html.empty()) {
      const std::string cf_html = BuildCfHtml(html);
      HGLOBAL memory = AllocGlobal(cf_html);
      if (memory != nullptr) {
        const UINT format = ::RegisterClipboardFormatW(L"HTML Format");
        if (format == 0 ||
            ::SetClipboardData(format, memory) == nullptr) {
          ::GlobalFree(memory);
          ok = false;
        }
      } else {
        ok = false;
      }
      if (ok) {
        // 部分应用只读 "text/html" 而不认 CF_HTML，两个格式都放一份。
        HGLOBAL raw = AllocGlobal(html);
        if (raw != nullptr) {
          const UINT raw_format = ::RegisterClipboardFormatW(L"text/html");
          if (raw_format == 0 ||
              ::SetClipboardData(raw_format, raw) == nullptr) {
            ::GlobalFree(raw);
            // 纯文本已经在剪贴板里，HTML 的次要格式失败不影响粘贴文字。
          }
        }
      }
    }
  }
  ::CloseClipboard();
  return ok;
}
