#include <windows.h>
#include <shlobj.h>
#include <wrl/client.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <flutter/flutter_engine.h>
#include <string>
#include <vector>

using Microsoft::WRL::ComPtr;
using Value = flutter::EncodableValue;

#include <mutex>
#include <deque>
#include <memory>

static std::wstring Wide(const std::string& utf8) {
  int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.c_str(), -1, nullptr, 0);
  if (!count) return {};
  std::wstring file(count, L'\0');
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.c_str(), -1, file.data(), count);
  file.resize(count - 1);
  return file;
}

// Ask the installed Windows thumbnail provider for a video frame off the UI thread.
static std::vector<uint8_t> VideoFrame(const std::wstring& file) {
  ComPtr<IShellItemImageFactory> factory;
  if (FAILED(SHCreateItemFromParsingName(file.c_str(), nullptr, IID_PPV_ARGS(&factory)))) return {};
  HBITMAP bitmap = nullptr;
  if (FAILED(factory->GetImage({512,512}, SIIGBF_THUMBNAILONLY, &bitmap))) return {};
  BITMAP bm{};
  GetObject(bitmap, sizeof(bm), &bm);
  std::vector<uint8_t> bytes;
  if (bm.bmWidth > 0 && bm.bmHeight > 0 && bm.bmWidth <= 1024 && bm.bmHeight <= 1024) {
    BITMAPINFO info{};
    info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    info.bmiHeader.biWidth = bm.bmWidth;
    info.bmiHeader.biHeight = bm.bmHeight;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    BITMAPFILEHEADER header{};
    header.bfType = 0x4d42;
    header.bfOffBits = sizeof(header) + sizeof(BITMAPINFOHEADER);
    header.bfSize = header.bfOffBits + bm.bmWidth * bm.bmHeight * 4;
    bytes.resize(header.bfSize);
    HDC dc = GetDC(nullptr);
    if (GetDIBits(dc, bitmap, 0, bm.bmHeight, bytes.data() + header.bfOffBits, &info, DIB_RGB_COLORS)) {
      memcpy(bytes.data(), &header, sizeof(header));
      memcpy(bytes.data()+sizeof(header), &info.bmiHeader, sizeof(BITMAPINFOHEADER));
    } else bytes.clear();
    ReleaseDC(nullptr, dc);
  }
  DeleteObject(bitmap);
  return bytes;
}

struct FrameRequest {
  HWND parent;
  std::wstring path;
  std::shared_ptr<flutter::MethodResult<Value>> result;
  std::vector<uint8_t> data;
};

static std::mutex frameMutex;
static std::deque<std::unique_ptr<FrameRequest>> readyFrames;

static DWORD WINAPI LoadFrame(void* param) {
  std::unique_ptr<FrameRequest> job(static_cast<FrameRequest*>(param));
  if (SUCCEEDED(CoInitializeEx(nullptr, COINIT_MULTITHREADED))) {
    job->data = VideoFrame(job->path);
    CoUninitialize();
  }
  std::lock_guard<std::mutex> lock(frameMutex);
  if (PostMessage(job->parent, WM_APP + 411, 0, 0)) readyFrames.push_back(std::move(job));
  return 0;
}

void FinishFrame() {
  std::unique_ptr<FrameRequest> job;
  {
    std::lock_guard<std::mutex> lock(frameMutex);
    if (readyFrames.empty()) return;
    job = std::move(readyFrames.front());
    readyFrames.pop_front();
  }
  job->result->Success(Value(std::move(job->data)));
}

static HRESULT DragObject(HWND window, IDataObject* data) {
  if (!(GetAsyncKeyState(VK_LBUTTON) & 0x8000)) return DRAGDROP_S_CANCEL;
  DWORD effect = 0;
  ReleaseCapture();
  HRESULT hr = SHDoDragDrop(window, data, nullptr, DROPEFFECT_COPY, &effect);
  POINT pt{};
  GetCursorPos(&pt);
  ScreenToClient(window, &pt);
  PostMessage(window, WM_LBUTTONUP, 0, MAKELPARAM(pt.x, pt.y));
  return hr;
}

static HRESULT ExportText(HWND window, const std::wstring& text) {
  ComPtr<IDataObject> data;
  HRESULT hr = SHCreateDataObject(nullptr, 0, nullptr, nullptr, IID_PPV_ARGS(&data));
  if (FAILED(hr)) return hr;
  FORMATETC fmt{CF_UNICODETEXT, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
  STGMEDIUM medium{};
  medium.tymed = TYMED_HGLOBAL;
  SIZE_T bytes = (text.size()+1)*sizeof(wchar_t);
  medium.hGlobal = GlobalAlloc(GMEM_MOVEABLE, bytes);
  if (!medium.hGlobal) return E_OUTOFMEMORY;
  auto dest = GlobalLock(medium.hGlobal);
  if (!dest) { GlobalFree(medium.hGlobal); return E_OUTOFMEMORY; }
  memcpy(dest, text.c_str(), bytes);
  GlobalUnlock(medium.hGlobal);
  hr = data->SetData(&fmt, &medium, TRUE);
  if (FAILED(hr)) { ReleaseStgMedium(&medium); return hr; }
  return DragObject(window, data.Get());
}

static HRESULT ExportHistory(HWND window, const flutter::EncodableList& paths,
                             bool drag) {
  if (paths.empty()) return E_INVALIDARG;
  std::vector<PCIDLIST_ABSOLUTE> ids;
  for (const auto& path : paths) {
    const auto& utf8 = std::get<std::string>(path);
    auto file = Wide(utf8);
    PIDLIST_ABSOLUTE id = ILCreateFromPathW(file.c_str());
    if (!id) break;
    ids.push_back(id);
  }
  ComPtr<IShellItemArray> items;
  HRESULT hr = ids.size() == paths.size()
      ? SHCreateShellItemArrayFromIDLists(static_cast<UINT>(ids.size()),
                                          ids.data(), &items)
      : HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND);
  for (auto id : ids) CoTaskMemFree(const_cast<PIDLIST_ABSOLUTE>(id));
  if (FAILED(hr)) return hr;
  ComPtr<IDataObject> data;
  hr = items->BindToHandler(nullptr, BHID_DataObject, IID_PPV_ARGS(&data));
  if (FAILED(hr)) return hr;
  if (!drag) {
    hr = OleSetClipboard(data.Get());
    return SUCCEEDED(hr) ? OleFlushClipboard() : hr;
  }
  return DragObject(window, data.Get());
}

void RegisterHistory(flutter::BinaryMessenger* messenger, HWND window) {
  flutter::MethodChannel<Value> channel(messenger, "localsend/history",
      &flutter::StandardMethodCodec::GetInstance());
  channel.SetMethodCallHandler([window](const auto& call, auto result) {
    if (call.method_name() == "frame") {
      auto job = std::make_unique<FrameRequest>();
      job->parent = GetAncestor(window, GA_ROOT);
      job->path = Wide(std::get<std::string>(*call.arguments()));
      job->result = std::move(result);
      auto* request = job.release();
      if (!QueueUserWorkItem(LoadFrame, request, WT_EXECUTEDEFAULT)) {
        request->result->Success(Value(std::vector<uint8_t>()));
        delete request;
      }
      return;
    }
    if (call.method_name() == "text") {
      HRESULT hr = ExportText(window, Wide(std::get<std::string>(*call.arguments())));
      if (FAILED(hr)) result->Error("text", std::to_string(hr));
      else result->Success();
      return;
    }
    if (call.method_name() != "copy" && call.method_name() != "drag") {
      result->NotImplemented();
      return;
    }
    HRESULT hr = ExportHistory(window, std::get<flutter::EncodableList>(*call.arguments()),
                               call.method_name() == "drag");
    if (FAILED(hr)) result->Error("shell", std::to_string(hr));
    else result->Success();
  });
}
