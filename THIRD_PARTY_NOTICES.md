# 第三方组件与许可

安卓 2.0.0 的运行时组件、修改范围和许可见 [Android 声明](mobile/assets/legal/native.txt)、[just_audio MIT](mobile/third_party/just_audio/LICENSE) 和[发行材料](https://github.com/sumusangan/KiloGuard/releases/tag/v2.0.0)。以下为 Windows 版说明。

应用基于 [KikoFlu v3.8.2](https://github.com/pa-jesusf/KikoFlu/tree/v3.8.2)，参见 [NOTICE](NOTICE) 和 [GPLv3 全文](LICENSE)。本文件末尾收录随源码提供的四个本地依赖的许可原文，覆盖本项目使用的 Windows 适配版本。

## 构建时获取的组件

[Flutter](https://github.com/flutter/flutter/blob/3.44.7/LICENSE) 采用 BSD 三条款许可。Dart 依赖的版本、来源和校验信息见 [pubspec.lock](pubspec.lock)，包括固定提交的 [audio_service](https://github.com/ryanheise/audio_service/tree/e0ce7e02a0759cf8aea997655351804517f2442d/audio_service)。应用的关于页可查看 Flutter 收集的许可。分发构建产物时应保留这些声明并另行检查原生库。

## Windows 音频库

KiloGuard 使用 libmpv 客户端接口。项目源码、依赖源码包和 Windows 客户端均不附带 libmpv 或其 FFmpeg 二进制文件。构建时不下载音频库。首次使用可选择自行提供兼容库，或明确同意后由客户端直接从 [mpv 官方发行页](https://github.com/mpv-player/mpv/releases/tag/v0.42.0) 获取 x64 LGPL 版。组件由用户独立安装，可自由替换。参见 [mpv 许可说明](https://github.com/mpv-player/mpv/blob/v0.42.0/Copyright)、[LGPLv3](COPYING.LESSER) 及 [GPLv3](LICENSE)。

- libmpv-v0.42.0-x86_64-w64-mingw32-lgpl.zip 的 SHA-256 为 `8e5f77430efc53ef175804ba6618527e3af0448a0dcabf04d3cc72659d1a6fce`。
- libmpv-2.dll 的 SHA-256 为 `94fb87247732c59915cd59808bc582e843a71c22214b7b6c1e5563aa8149cef4`。

这些散列仅供验证上游文件，不是再分发许可。请勿把安装后的 DLL 放回发布包，除非已另行核实其完整对应源码和全部许可义务。

## 系统媒体控制

[smtc_windows 0.1.3](https://github.com/KRTirtho/frb_plugins/tree/smtc_windows-v0.1.3/packages/smtc_windows) 采用 MIT 许可，版权归 Kingkor Roy Tirtho。构建时核对官方 Windows 归档，SHA-256 为 `3cdf33f39fe9a4d0d7068fdac35b5c5f7290d84e5a654edfda08f7df96d4e93a`。对应发布标签的 Rust 工程、Cargo.lock 和依赖源码随依赖源码包提供。

## just_audio_media_kit 2.1.0

~~~text
This is free and unencumbered software released into the public domain.

Anyone is free to copy, modify, publish, use, compile, sell, or
distribute this software, either in source code form or as a compiled
binary, for any purpose, commercial or non-commercial, and by any
means.

In jurisdictions that recognize copyright laws, the author or authors
of this software dedicate any and all copyright interest in the
software to the public domain. We make this dedication for the benefit
of the public at large and to the detriment of our heirs and
successors. We intend this dedication to be an overt act of
relinquishment in perpetuity of all present and future rights to this
software under copyright law.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
IN NO EVENT SHALL THE AUTHORS BE LIABLE FOR ANY CLAIM, DAMAGES OR
OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
OTHER DEALINGS IN THE SOFTWARE.

For more information, please refer to <https://unlicense.org>
~~~

## media-kit 1.2.1

~~~text
MIT License

Copyright (c) 2021 & onwards Hitesh Kumar Saini <saini123hitesh@gmail.com>

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
~~~

## private-paths 2.3.0

~~~text
Copyright 2013 The Flutter Authors. All rights reserved.

Redistribution and use in source and binary forms, with or without modification,
are permitted provided that the following conditions are met:

    * Redistributions of source code must retain the above copyright
      notice, this list of conditions and the following disclaimer.
    * Redistributions in binary form must reproduce the above
      copyright notice, this list of conditions and the following
      disclaimer in the documentation and/or other materials provided
      with the distribution.
    * Neither the name of Google Inc. nor the names of its
      contributors may be used to endorse or promote products derived
      from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE LIABLE FOR
ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
~~~

## real_liquid_glass 0.3.0

~~~text
MIT License

Copyright (c) 2026 Taiwo Olanrewaju

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
~~~

## audio_metadata_reader 1.8.1

https://pub.dev/packages/audio_metadata_reader

MIT License

Copyright (c) 2023 Clément Béal

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
