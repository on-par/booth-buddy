# Third-party notices

## atem-connection (Sofie Automation / NRK)

The ATEM client in `Packages/BoothKit/Sources/BoothBrainCore/ATEM/` (`ATEMPacket.swift`, `ATEMClient.swift`,
and the state handling in `ATEMSwitcherService.swift`) is a Swift port, written from reading the upstream source,
of the packet framing, hello handshake, ACK and reliable-send logic (packet ids, ACK tracking, retransmit,
in-order receive buffer), a subset of the command parsers (program/preview, inputs, product, transition position,
macro properties and run status, streaming/recording status and duration) and the write commands for preview,
program, cut, auto, macro run, streaming and recording of:

- https://github.com/Sofie-Automation/sofie-atem-connection

Licensed under the MIT License.

```
MIT License

Copyright (c) 2023 Norsk rikskringkasting AS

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
```
