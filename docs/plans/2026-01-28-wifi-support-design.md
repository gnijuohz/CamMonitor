# WiFi Support Design Document

## Overview

Add WiFi connectivity to CamMonitor as an alternative to USB-C, using Sony's PTP-IP protocol.

## Protocol Research Summary

### Sony PTP-IP Protocol

Sony cameras (including a6700) use a proprietary extension of PTP (Picture Transfer Protocol) over IP.

**Connection Architecture:**
- TCP port 15740 (standard PTP-IP port)
- Possibly separate ports for: command/data, events, live view stream

**Handshake Sequence (based on reverse engineering):**
1. TCP connect to camera IP:15740
2. Send Init Command Request (with app GUID and friendly name)
3. Receive Init Command Ack
4. Send Init Event Request
5. Receive Init Event Ack
6. Open Session
7. Sony-specific auth: `SDIOConnect(1)` → `SDIOConnect(2)` → `SDIOGetExtDeviceInfo` → `SDIOConnect(3)`

**Sony Operation Codes:**
| Operation | Code |
|-----------|------|
| SDIOConnect | 0x9201 |
| SDIOGetExtDeviceInfo | 0x9202 |
| SonyGetDevicePropDesc | 0x9203 |
| SonyGetDevicePropValue | 0x9204 |
| SetControlDeviceA | 0x9205 |
| GetControlDeviceDesc | 0x9206 |
| SetControlDeviceB | 0x9207 |
| GetAllDevicePropData | 0x9209 |

**Live View:**
- Likely separate TCP connection
- Stream of JPEG frames with headers
- Frame format: `[common header 8 bytes][payload header 128 bytes][JPEG data][padding]`

## Implementation Plan

### Phase 1: PTP-IP Foundation
- [ ] Create `PtpIpClient` class for TCP communication
- [ ] Implement PTP packet encoding/decoding
- [ ] Implement basic handshake sequence
- [ ] Test connection to camera

### Phase 2: Sony Protocol
- [ ] Implement Sony-specific operation codes
- [ ] Implement SDIOConnect authentication sequence
- [ ] Parse device properties
- [ ] Handle events

### Phase 3: Live View
- [ ] Discover live view stream endpoint
- [ ] Implement frame receiver
- [ ] Parse JPEG frames from stream
- [ ] Integrate with existing Metal rendering pipeline

### Phase 4: Integration
- [ ] Add WiFi connection UI
- [ ] Camera discovery (if possible, or manual IP entry)
- [ ] Switch between USB and WiFi modes
- [ ] Handle disconnections gracefully

## File Structure

```
CamMonitor/
├── WiFi/
│   ├── PtpIpClient.swift         # Low-level PTP-IP TCP client
│   ├── PtpPacket.swift           # PTP packet structures
│   ├── SonyPtpCamera.swift       # Sony-specific protocol
│   ├── LiveViewReceiver.swift    # Live view stream handling
│   └── WiFiCameraManager.swift   # High-level WiFi camera management
```

## References

- [Alpha-Fairy Reverse Engineering](https://github.com/frank26080115/alpha-fairy/blob/main/doc/Camera-Reverse-Engineering.md)
- [sequoia-ptpy Sony Extension](https://github.com/Parrot-Developers/sequoia-ptpy/blob/master/ptpy/extensions/sony.py)
- [PTP-IP Golang Implementation](https://github.com/malc0mn/ptp-ip)
- [Sony Live View Protocol](https://github.com/erik-smit/sony-camera-api/blob/master/liveView.py)

## Risks & Unknowns

1. **a6700 compatibility** - Protocol may differ from researched cameras
2. **Live view stream** - Exact endpoint/format needs discovery
3. **Pairing** - May require user interaction on camera
4. **Stability** - Protocol may change with firmware updates
