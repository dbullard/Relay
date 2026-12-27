# Third-party components

The MIT License in the repository root applies to Relay-owned source. It does not override any dependency's terms.

| Component | Use | License / source |
|---|---|---|
| Sparkle 2.10.1 | macOS updates | [Sparkle license and notices](https://github.com/sparkle-project/Sparkle/blob/2.10.1/LICENSE); resolved through Swift Package Manager |
| MCP Swift SDK 1.0.0 | `relay-mcp` helper only (AI Access) | [Apache 2.0, with parts still under MIT](https://github.com/modelcontextprotocol/swift-sdk/blob/1.0.0/LICENSE); Swift Package Manager |
| swift-log 1.18.0 | `relay-mcp` helper, for the MCP SDK | [Apache 2.0](https://github.com/apple/swift-log/blob/1.18.0/LICENSE.txt) and [notices](https://github.com/apple/swift-log/blob/1.18.0/NOTICE.txt) |
| swift-system 1.9.1 | `relay-mcp` helper, for the MCP SDK | [Apache 2.0 with Runtime Library Exception](https://github.com/apple/swift-system/blob/1.9.1/LICENSE.txt) |
| swift-crypto 5.4.0 | `relay-mcp` helper, for the MCP SDK. On a Mac it uses Apple's CryptoKit. | [Apache 2.0](https://github.com/apple/swift-crypto/blob/5.4.0/LICENSE.txt) and [notices](https://github.com/apple/swift-crypto/blob/5.4.0/NOTICE.txt) |
| Yams 6.4.1, which includes LibYAML | `relay-mcp` helper, for the MCP SDK | [MIT](https://github.com/jpsim/Yams/blob/6.4.1/LICENSE), and [MIT for LibYAML](https://github.com/yaml/libyaml/blob/0.2.5/License) |
| NDI headers | SDK interface declarations | MIT notices included in each vendored header; those notices apply to the individual files, not the entire SDK |
| NDI runtime | Optional video discovery/receiving | Proprietary, separately obtained; **not distributed in this repository**. [NDI SDK terms](https://docs.ndi.video/all/developing-with-ndi/sdk/licensing) |
| Avalonia 12.2.2 | Relay for Windows interface | [MIT](https://github.com/AvaloniaUI/Avalonia/blob/12.2.2/licence.md); NuGet. Includes SkiaSharp and HarfBuzzSharp (MIT) |
| System.Security.Cryptography.ProtectedData 10.0.16 | Relay for Windows, to encrypt the Planning Center sign-in | [MIT](https://github.com/dotnet/dotnet/blob/main/LICENSE.TXT); NuGet |
| Avalonia.Controls.WebView 12.1.2 | Relay for Windows, for the Webpage module. It uses the Edge WebView2 already on the PC. | [MIT](https://licenses.nuget.org/MIT); NuGet |
| PDFium 162.0.8230 | Relay for Windows, to draw PDFs in the Document module | [BSD-3-Clause and Apache 2.0](https://pdfium.googlesource.com/pdfium/+/refs/heads/main/LICENSE), with notices for the parts it includes; built by [pdfium-binaries](https://github.com/bblanchon/pdfium-binaries); NuGet |
| NAudio.Wasapi 3.4.0 and NAudio.Core | Relay for Windows, to listen to audio inputs | [MIT](https://github.com/naudio/NAudio/blob/master/license.txt); NuGet |
| C#/WinRT and the Windows SDK projection (Microsoft.Windows.SDK.NET.Ref 10.0.19041.87) | Relay for Windows, to control the music apps on the PC | [MIT for C#/WinRT](https://github.com/microsoft/CsWinRT/blob/master/LICENSE), and the [Windows SDK license](https://aka.ms/WinSDKLicenseURL) for the projection; NuGet |
| sherpa-onnx 2.0.4 | Relay for Windows, to turn speech into text on the PC | [Apache 2.0](https://github.com/k2-fsa/sherpa-onnx/blob/master/LICENSE); includes [ONNX Runtime](https://github.com/microsoft/onnxruntime/blob/main/LICENSE) (MIT); NuGet |
| SharpZipLib 1.4.2 | Relay for Windows, to unpack speech models | [MIT](https://github.com/icsharpcode/SharpZipLib/blob/master/LICENSE.txt); NuGet |
| NVIDIA speech models | Optional, for Live Transcription in Relay for Windows | Downloaded by the person who wants one; **not distributed in this repository or with Relay**. [Nemotron Speech Streaming](https://huggingface.co/nvidia/nemotron-speech-streaming-en-0.6b) under the NVIDIA Open Model License, [FastConformer](https://huggingface.co/nvidia/stt_en_fastconformer_hybrid_large_streaming_multi) under CC BY 4.0, and [Nemotron 3.5 ASR Streaming](https://huggingface.co/nvidia/nemotron-3.5-asr-streaming-0.6b) under the OpenMDW License 1.1 |
| BouncyCastle.Cryptography 2.7.0 | Relay for Windows, for the keys linked computers share | [MIT](https://www.bouncycastle.org/licence.html); NuGet |
| Inter | Relay for Windows typeface, through Avalonia.Fonts.Inter | [SIL Open Font License 1.1](https://github.com/rsms/inter/blob/master/LICENSE.txt) |
| Lucide | Relay for Windows icons | [ISC, with parts under MIT](windows/src/Relay.Desktop/Assets/lucide-license.txt) |

Preserve the licenses and notices included with these components. Dependency source code obtained by the package manager may contain additional third-party notices; distributors must retain the applicable notices and satisfy those components' terms. Apple frameworks, system assets, and separately installed vendor software remain subject to their own terms.
