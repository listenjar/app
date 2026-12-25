// Stands in for the Windows SDK's header of this name, which zig doesn't
// ship: what runner/notifications.cpp uses of it, for check.sh.
#pragma once
#include <inspectable.h>

inline constexpr WCHAR RuntimeClass_Windows_Data_Xml_Dom_XmlDocument[] =
    L"Windows.Data.Xml.Dom.XmlDocument";

namespace ABI::Windows::Data::Xml::Dom {

struct IXmlDocument : IInspectable {};

struct IXmlDocumentIO : IInspectable {
  virtual HRESULT STDMETHODCALLTYPE LoadXml(HSTRING xml) = 0;
};

}  // namespace ABI::Windows::Data::Xml::Dom

__CRT_UUID_DECL(ABI::Windows::Data::Xml::Dom::IXmlDocument, 0xf7f3a506, 0x1e87, 0x42d6, 0xbc, 0xfb, 0xb8, 0xc8, 0x09, 0xfa, 0x54, 0x94)
__CRT_UUID_DECL(ABI::Windows::Data::Xml::Dom::IXmlDocumentIO, 0x6cd0e74e, 0xee65, 0x4489, 0x9e, 0xbf, 0xca, 0x43, 0xe8, 0x7b, 0xa6, 0x37)
