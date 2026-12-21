import AppKit
import Foundation
import Observation
import SwiftUI

extension StickStore {
    func saveWebhook(url: String, kind: String, filter: String, autoClean: Bool, for id: String) {
        runHardwareAction(stickID: id, label: L("保存短信远程转发与 SIM 自动清理设置", "Save SMS Forwarding & SIM Auto-Clean")) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.saveWebhookConfig(url: url, kind: kind, filter: filter, autoClean: autoClean, for: id)
        }
    }

    // MARK: - SMS

    func markThreadRead(contact: String, stickID: String) {
        var added = false
        updateStick(stickID) { stick in
            guard let tIdx = stick.smsThreads.firstIndex(where: { $0.contact == contact }) else { return }
            for mIdx in stick.smsThreads[tIdx].messages.indices {
                stick.smsThreads[tIdx].messages[mIdx].isRead = true
                let k = stick.smsThreads[tIdx].messages[mIdx].storageKey
                if !k.isEmpty {
                    if readSMSKeys.insert("\(stickID)|\(k)").inserted {
                        added = true
                    }
                }
            }
        }
        if added {
            UserDefaults.standard.set(Array(readSMSKeys), forKey: "mysticks.readSMSKeys")
        }
    }

    func sendSMS(to contact: String, displayName: String? = nil, body: String, stickID: String) {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let stick = sticks.first(where: { $0.id == stickID }) else { return }

        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            if stick.isSIMMissing {
                showToast(L("当前棒子未检测到 SIM 卡（sim-missing），无法发短信", "No SIM card detected; cannot send SMS"))
                return
            }
            runHardwareAction(stickID: stickID, label: L("发送短信至 \(contact)", "Send SMS to \(contact)")) {
                await self.ensureHTTPChannel(for: stickID)
                try await self.httpClient.sendSMS(number: contact, text: trimmed, for: stickID)
            }
        }

        guard demoModeEnabled else { return }
        let msg = SMSMessage(sender: "我", body: trimmed, date: Date(), isIncoming: false, isRead: true)
        updateStick(stickID) { s in
            if let idx = s.smsThreads.firstIndex(where: { $0.contact == contact }) {
                s.smsThreads[idx].messages.append(msg)
            } else {
                s.smsThreads.insert(SMSThread(contact: contact, displayName: displayName ?? contact, messages: [msg]), at: 0)
            }
        }
    }

    func deleteSMS(_ message: SMSMessage, for stickID: String, archiveOnly: Bool = false) {
        guard let stick = sticks.first(where: { $0.id == stickID }) else { return }
        if stick.isLiveHardware, !demoModeEnabled, (!message.modemSMSID.isEmpty || !message.storageKey.isEmpty) {
            runHardwareAction(stickID: stickID, label: L("删除短信", "Delete SMS")) {
                await self.ensureHTTPChannel(for: stickID)
                try await self.httpClient.deleteSMS(id: archiveOnly ? "" : message.modemSMSID, key: message.storageKey, for: stickID)
            }
        }
        guard demoModeEnabled else { return }
        updateStick(stickID) { s in
            for idx in s.smsThreads.indices {
                s.smsThreads[idx].messages.removeAll { $0.id == message.id || (!message.storageKey.isEmpty && $0.storageKey == message.storageKey) }
            }
            s.smsThreads.removeAll { $0.messages.isEmpty }
        }
    }

    func simulateIncomingOTP(for id: String) {
        simulatedSMSAdded.insert(id)
        let code = String(Int.random(in: 100000...999999))
        let body = "【Homelab 验证】您的登录验证码是 \(code)，5 分钟内有效，请勿泄露给他人。"
        let msg = SMSMessage(sender: "10690999", body: body, date: Date(), isIncoming: true, isRead: false, storageKey: "sim-\(code)")
        updateStick(id) { stick in
            if let idx = stick.smsThreads.firstIndex(where: { $0.contact == "10690999" }) {
                stick.smsThreads[idx].messages.append(msg)
            } else {
                stick.smsThreads.insert(SMSThread(contact: "10690999", displayName: "Homelab 验证", messages: [msg]), at: 0)
            }
            stick.logs.insert(DiagnosticLogEntry(date: Date(), level: .info, message: "模拟短信到达（提取验证码 \(code)）"), at: 0)
        }
        SMSNotifier.shared.postIncomingSMS(sender: "10690999", body: body, otp: code)
        showToast(L("收到模拟验证码：\(code)", "Simulated OTP received: \(code)"))
    }

    // MARK: - Voice Call

    func startCallDurationTimer() {
        callTimerTask?.cancel()
        callTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                await MainActor.run { self?.activeCallDuration += 1 }
            }
        }
    }

    func stopCallDurationTimer() {
        callTimerTask?.cancel()
        callTimerTask = nil
        activeCallNumber = nil
        activeCallDuration = 0
    }

    func startCall(number: String) {
        let clean = number.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let stick = selectedStick

        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            if stick.isSIMMissing {
                showToast(L("未插 SIM 卡（仅紧急呼叫模式），请插卡后或切演示模式测试", "No SIM inserted (emergency calls only)"))
                return
            }
            runHardwareAction(stickID: stick.id, label: L("发起呼叫 \(clean)", "Dial \(clean)")) {
                await self.ensureHTTPChannel(for: stick.id)
                _ = try await self.httpClient.dialCall(number: clean, for: stick.id)
            }
        }

        guard demoModeEnabled else { return }
        activeCallNumber = clean
        activeCallDuration = 0
        startCallDurationTimer()
    }

    func acceptCall(_ call: LiveCallRecord, for stickID: String) {
        runHardwareAction(stickID: stickID, label: L("接听来电 \(call.number)", "Answer \(call.number)")) {
            await self.ensureHTTPChannel(for: stickID)
            try await self.httpClient.acceptCall(id: call.id, for: stickID)
        }
    }

    func hangupCall(_ call: LiveCallRecord? = nil, for stickID: String? = nil) {
        let targetID = stickID ?? selectedStickID
        guard let stick = sticks.first(where: { $0.id == targetID }) else { return }
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled, !stick.isSIMMissing {
            let label = call.map { L("挂断 \($0.number)", "Hang up \($0.number)") } ?? L("挂断所有通话", "Hang up all calls")
            runHardwareAction(stickID: targetID, label: label) {
                await self.ensureHTTPChannel(for: targetID)
                try await self.httpClient.hangupCall(id: call?.id, for: targetID)
            }
        }
        stopCallDurationTimer()
    }

    func endCall() {
        hangupCall(nil, for: selectedStickID)
    }

    func sendDTMF(_ digit: String, for stickID: String) {
        guard !demoModeEnabled, let stick = sticks.first(where: { $0.id == stickID }),stick.isConnected,stick.isLiveHardware,
              let active = stick.liveCalls.first(where: { $0.state.lowercased() == "active" }) else {
            return
        }
        Task { [weak self] in
            guard let self else { return }
            await self.ensureHTTPChannel(for: stickID)
            do {
                try await self.httpClient.sendDTMF(id: active.id, dtmf: digit, for: stickID)
                self.showToast(L("已发送 DTMF 按键：\(digit)", "Sent DTMF tone: \(digit)"))
            } catch {
                self.showToast(L("发送按键失败：\(error.localizedDescription)", "DTMF failed: \(L10n.translateDynamic(error.localizedDescription))"))
            }
        }
    }

    func clearTerminatedCalls(for stickID: String) {
        runHardwareAction(stickID: stickID, label: L("清理已结束通话记录", "Clear Ended Calls")) {
            await self.ensureHTTPChannel(for: stickID)
            try await self.httpClient.clearTerminatedCalls(for: stickID)
        }
    }
}
