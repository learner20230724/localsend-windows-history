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

static HRESULT ExportHistory(HWND window, const flutter::EncodableList& paths,
                             bool drag) {
  if (paths.empty()) return E_INVALIDARG;
  std::vector<PCIDLIST_ABSOLUTE> ids;
  for (const auto& path : paths) {
    const auto& utf8 = std::get<std::string>(path);
    int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.c_str(), -1, nullptr, 0);
    if (!count) break;
    std::wstring file(count, L'\0');
    MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.c_str(), -1, file.data(), count);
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
  if (!(GetAsyncKeyState(VK_LBUTTON) & 0x8000)) return DRAGDROP_S_CANCEL;
  DWORD effect = 0;
  ReleaseCapture();
  hr = SHDoDragDrop(window, data.Get(), nullptr, DROPEFFECT_COPY, &effect);
  // The nested OLE loop consumes the physical up event.
  POINT pt{};
  GetCursorPos(&pt);
  ScreenToClient(window, &pt);
  PostMessage(window, WM_LBUTTONUP, 0, MAKELPARAM(pt.x, pt.y));
  return hr;
}

void RegisterHistory(flutter::BinaryMessenger* messenger, HWND window) {
  flutter::MethodChannel<Value> channel(messenger, "localsend/history",
      &flutter::StandardMethodCodec::GetInstance());
  channel.SetMethodCallHandler([window](const auto& call, auto result) {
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
