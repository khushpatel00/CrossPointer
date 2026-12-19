//
//  ConnectionMonitor.swift
//  CrossPointer Mac
//
//  Lightweight performance telemetry and latency instrumentation (Avg/P50/P95/P99).
//  Aggregates counters atomically and publishes UI snapshots at 2 Hz so SwiftUI
//  never contends with the input hot path.
//

import Foundation
import os

struct PerformanceSnapshot {
    var capturedEventsPerSec: Int = 0
    var txMovementPacketsPerSec: Int = 0
    var txTotalPacketsPerSec: Int = 0
    var rxPacketsPerSec: Int = 0
    var injectedEventsPerSec: Int = 0
    var droppedPackets: UInt64 = 0
    var outOfOrderPackets: UInt64 = 0
    var avgLatencyMs: Double = 0
    var p50LatencyMs: Double = 0
    var p95LatencyMs: Double = 0
    var p99LatencyMs: Double = 0
    var daemonAvgProcessUs: UInt32 = 0
    var daemonCpuPercent: Double = 0
    var hidBackendDescription: String = "Unknown"
    var connectionInterruptions: Int = 0
}

class ConnectionMonitor: ObservableObject {
    @Published var snapshot = PerformanceSnapshot()

    private var lock = os_unfair_lock_s()
    private var capturedCount: Int = 0
    private var txMovementCount: Int = 0
    private var txTotalCount: Int = 0
    private var latencySamplesMs: [Double] = []
    private let maxSamples = 200

    private var daemonRxPerSec: Int = 0
    private var daemonInjectedPerSec: Int = 0
    private var daemonDropped: UInt64 = 0
    private var daemonOutOfOrder: UInt64 = 0
    private var daemonAvgProcessUs: UInt32 = 0
    private var daemonCpuPercent: Double = 0
    private var hidBackendCode: UInt8 = 0
    private var interruptions: Int = 0

    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.publishSnapshot()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func recordCapturedEvent() {
        os_unfair_lock_lock(&lock)
        capturedCount += 1
        os_unfair_lock_unlock(&lock)
    }

    func recordSentPacket(isMovement: Bool) {
        os_unfair_lock_lock(&lock)
        txTotalCount += 1
        if isMovement {
            txMovementCount += 1
        }
        os_unfair_lock_unlock(&lock)
    }

    func recordPong(t1Ns: UInt64, daemonRxUs: UInt64, daemonTxUs: UInt64) {
        guard t1Ns > 0 else { return }
        let t4Ns = DispatchTime.now().uptimeNanoseconds
        guard t4Ns > t1Ns else { return }

        let rttNs = Double(t4Ns - t1Ns)
        let daemonProcNs = (daemonTxUs >= daemonRxUs) ? Double(daemonTxUs - daemonRxUs) * 1000.0 : 0.0
        let oneWayTransportMs = max(0.0, (rttNs - daemonProcNs) / 2_000_000.0)

        os_unfair_lock_lock(&lock)
        latencySamplesMs.append(oneWayTransportMs)
        if latencySamplesMs.count > maxSamples {
            latencySamplesMs.removeFirst(latencySamplesMs.count - maxSamples)
        }
        os_unfair_lock_unlock(&lock)
    }

    func recordDaemonTelemetry(_ report: TelemetryReportPayload) {
        os_unfair_lock_lock(&lock)
        daemonRxPerSec = Int(report.rxPacketsPerSec)
        daemonInjectedPerSec = Int(report.eventsInjectedPerSec)
        daemonDropped = UInt64(report.droppedPackets)
        daemonOutOfOrder = UInt64(report.outOfOrderPackets)
        daemonAvgProcessUs = report.avgProcessUs
        daemonCpuPercent = Double(report.cpuTenthsPercent) / 10.0
        hidBackendCode = report.hidBackendCode
        os_unfair_lock_unlock(&lock)
    }

    func recordInterruption() {
        os_unfair_lock_lock(&lock)
        interruptions += 1
        os_unfair_lock_unlock(&lock)
    }

    func reset() {
        os_unfair_lock_lock(&lock)
        capturedCount = 0
        txMovementCount = 0
        txTotalCount = 0
        latencySamplesMs.removeAll()
        daemonRxPerSec = 0
        daemonInjectedPerSec = 0
        daemonDropped = 0
        daemonOutOfOrder = 0
        daemonAvgProcessUs = 0
        daemonCpuPercent = 0
        interruptions = 0
        os_unfair_lock_unlock(&lock)
        publishSnapshot()
    }

    private func publishSnapshot() {
        os_unfair_lock_lock(&lock)
        let cap = capturedCount
        let mov = txMovementCount
        let tot = txTotalCount
        capturedCount = 0
        txMovementCount = 0
        txTotalCount = 0

        let samples = latencySamplesMs.sorted()
        let rx = daemonRxPerSec
        let inj = daemonInjectedPerSec
        let drop = daemonDropped
        let ooo = daemonOutOfOrder
        let procUs = daemonAvgProcessUs
        let cpu = daemonCpuPercent
        let backend = hidBackendCode
        let inter = interruptions
        os_unfair_lock_unlock(&lock)

        let avg = samples.isEmpty ? 0.0 : samples.reduce(0, +) / Double(samples.count)
        let p50 = percentile(samples, 0.50)
        let p95 = percentile(samples, 0.95)
        let p99 = percentile(samples, 0.99)

        let backendName: String
        switch backend {
        case 1: backendName = "IOHIDUserDevice (Kernel Virtual HID)"
        case 2: backendName = "IOHIDEventSystemClient (Fallback)"
        default: backendName = "Unknown"
        }

        let snap = PerformanceSnapshot(
            capturedEventsPerSec: cap,
            txMovementPacketsPerSec: mov,
            txTotalPacketsPerSec: tot,
            rxPacketsPerSec: rx,
            injectedEventsPerSec: inj,
            droppedPackets: drop,
            outOfOrderPackets: ooo,
            avgLatencyMs: avg,
            p50LatencyMs: p50,
            p95LatencyMs: p95,
            p99LatencyMs: p99,
            daemonAvgProcessUs: procUs,
            daemonCpuPercent: cpu,
            hidBackendDescription: backendName,
            connectionInterruptions: inter
        )

        DispatchQueue.main.async {
            self.snapshot = snap
        }
    }

    private func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0.0 }
        let idx = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * p)))
        return sorted[idx]
    }
}
