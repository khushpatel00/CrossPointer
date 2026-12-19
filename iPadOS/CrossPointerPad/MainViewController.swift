//
//  MainViewController.swift
//  CrossPointer iPad
//
//  Configuration, status & diagnostics UI for crosspointerd.
//

import UIKit
import Combine

class MainViewController: UIViewController {

    private var usbManager: IPadUSBManager?
    private var inputManager: IPadInputManager?
    private var ownershipManager: IPadOwnershipManager?
    private var cancellables: Set<AnyCancellable> = []

    private var connectionLabel: UILabel!
    private var ownershipLabel: UILabel!
    private var backendLabel: UILabel!
    private var eventLabel: UILabel!
    private var statisticsLabel: UILabel!
    private var toggleButton: UIButton!
    private var resetButton: UIButton!

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        setupManagers()
    }

    private func setupUI() {
        view.backgroundColor = .systemBackground

        let scrollView = UIScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        let stackView = UIStackView()
        stackView.axis = .vertical
        stackView.spacing = 16
        stackView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stackView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            stackView.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 24),
            stackView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -24),
            stackView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stackView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
        ])

        // Header
        let headerView = UIView()
        let titleLabel = UILabel()
        titleLabel.text = "CrossPointer"
        titleLabel.font = .systemFont(ofSize: 32, weight: .bold)
        titleLabel.textAlignment = .center

        let subtitleLabel = UILabel()
        subtitleLabel.text = "System HID Companion • Background Daemon Mode"
        subtitleLabel.font = .systemFont(ofSize: 15)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.textAlignment = .center

        let headerStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        headerStack.axis = .vertical
        headerStack.spacing = 6
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        headerView.addSubview(headerStack)
        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: headerView.topAnchor),
            headerStack.bottomAnchor.constraint(equalTo: headerView.bottomAnchor),
            headerStack.leadingAnchor.constraint(equalTo: headerView.leadingAnchor),
            headerStack.trailingAnchor.constraint(equalTo: headerView.trailingAnchor),
        ])
        stackView.addArrangedSubview(headerView)

        // Daemon & Connection Status Card
        let statusCard = createCard()
        let statusStack = makeCardStack(in: statusCard)
        let statusTitle = UILabel()
        statusTitle.text = "Daemon & USB Status"
        statusTitle.font = .systemFont(ofSize: 18, weight: .semibold)
        statusStack.addArrangedSubview(statusTitle)

        connectionLabel = UILabel()
        connectionLabel.text = "Checking crosspointerd..."
        connectionLabel.font = .systemFont(ofSize: 16, weight: .medium)
        connectionLabel.numberOfLines = 0
        statusStack.addArrangedSubview(connectionLabel)

        ownershipLabel = UILabel()
        ownershipLabel.text = "Input: Mac"
        ownershipLabel.font = .systemFont(ofSize: 16, weight: .medium)
        statusStack.addArrangedSubview(ownershipLabel)

        backendLabel = UILabel()
        backendLabel.text = "HID Backend: Checking..."
        backendLabel.font = .systemFont(ofSize: 14)
        backendLabel.textColor = .secondaryLabel
        backendLabel.numberOfLines = 0
        statusStack.addArrangedSubview(backendLabel)
        stackView.addArrangedSubview(statusCard)

        // Last Event Card
        let eventCard = createCard()
        let eventStack = makeCardStack(in: eventCard)
        let eventTitle = UILabel()
        eventTitle.text = "Diagnostics"
        eventTitle.font = .systemFont(ofSize: 18, weight: .semibold)
        eventStack.addArrangedSubview(eventTitle)

        eventLabel = UILabel()
        eventLabel.text = "Waiting for daemon..."
        eventLabel.font = .systemFont(ofSize: 14)
        eventLabel.textColor = .secondaryLabel
        eventLabel.numberOfLines = 0
        eventStack.addArrangedSubview(eventLabel)
        stackView.addArrangedSubview(eventCard)

        // Statistics Card
        let statsCard = createCard()
        let statsStack = makeCardStack(in: statsCard)
        let statsTitle = UILabel()
        statsTitle.text = "Daemon Statistics"
        statsTitle.font = .systemFont(ofSize: 18, weight: .semibold)
        statsStack.addArrangedSubview(statsTitle)

        statisticsLabel = UILabel()
        statisticsLabel.text = "Bytes sent: 0\nBytes received: 0\nPackets sent: 0\nPackets received: 0\nHID events injected: 0\nErrors: 0"
        statisticsLabel.font = .monospacedDigitSystemFont(ofSize: 14, weight: .regular)
        statisticsLabel.textColor = .secondaryLabel
        statisticsLabel.numberOfLines = 0
        statsStack.addArrangedSubview(statisticsLabel)
        stackView.addArrangedSubview(statsCard)

        // Action Buttons
        toggleButton = UIButton(type: .system)
        toggleButton.setTitle("Request Control", for: .normal)
        toggleButton.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        toggleButton.backgroundColor = .systemBlue
        toggleButton.setTitleColor(.white, for: .normal)
        toggleButton.layer.cornerRadius = 12
        toggleButton.addTarget(self, action: #selector(toggleOwnership), for: .touchUpInside)
        toggleButton.isEnabled = false
        toggleButton.heightAnchor.constraint(equalToConstant: 52).isActive = true
        stackView.addArrangedSubview(toggleButton)

        resetButton = UIButton(type: .system)
        resetButton.setTitle("Reset Daemon Statistics", for: .normal)
        resetButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        resetButton.addTarget(self, action: #selector(resetStats), for: .touchUpInside)
        stackView.addArrangedSubview(resetButton)

        let noteLabel = UILabel()
        noteLabel.text = "USB transport & virtual HID input run inside the background daemon (com.crosspointer.input). You can minimize or close this app without affecting mouse or keyboard control."
        noteLabel.font = .systemFont(ofSize: 13)
        noteLabel.textColor = .secondaryLabel
        noteLabel.textAlignment = .center
        noteLabel.numberOfLines = 0
        stackView.addArrangedSubview(noteLabel)
    }

    private func createCard() -> UIView {
        let card = UIView()
        card.backgroundColor = .secondarySystemBackground
        card.layer.cornerRadius = 12
        card.translatesAutoresizingMaskIntoConstraints = false
        return card
    }

    private func makeCardStack(in card: UIView) -> UIStackView {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
        ])
        return stack
    }

    private func setupManagers() {
        guard let appDelegate = UIApplication.shared.delegate as? AppDelegate else { return }
        usbManager = appDelegate.usbManager
        inputManager = appDelegate.inputManager
        ownershipManager = appDelegate.ownershipManager

        usbManager?.$latestSnapshot
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshUI()
            }
            .store(in: &cancellables)

        usbManager?.$connectionState
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshUI()
            }
            .store(in: &cancellables)

        refreshUI()
    }

    private func refreshUI() {
        guard let usbManager = usbManager else { return }

        connectionLabel.text = usbManager.connectionState.description
        switch usbManager.connectionState {
        case .connected:
            connectionLabel.textColor = .systemGreen
            toggleButton.isEnabled = true
        case .listening:
            connectionLabel.textColor = .systemYellow
            toggleButton.isEnabled = false
        case .daemonUnavailable, .failed:
            connectionLabel.textColor = .systemRed
            toggleButton.isEnabled = false
        }

        if let s = usbManager.latestSnapshot {
            backendLabel.text = "HID Backend: \(s.hidBackend)\nMouse ready: \(s.virtualMouseReady ? "Yes" : "No") • Keyboard ready: \(s.virtualKeyboardReady ? "Yes" : "No")"
            eventLabel.text = s.diagnosticMessage.isEmpty ? s.lastEvent : "\(s.lastEvent)\n\n\(s.diagnosticMessage)"
            if s.ownedByMac {
                ownershipLabel.text = "Input: iPad (System HID active)"
                ownershipLabel.textColor = .systemBlue
                toggleButton.setTitle("Release to Mac", for: .normal)
                toggleButton.backgroundColor = .systemRed
            } else {
                ownershipLabel.text = "Input: Mac"
                ownershipLabel.textColor = .systemGreen
                toggleButton.setTitle("Request Control", for: .normal)
                toggleButton.backgroundColor = .systemBlue
            }

            let sent = ByteCountFormatter.string(fromByteCount: Int64(s.bytesSent), countStyle: .binary)
            let received = ByteCountFormatter.string(fromByteCount: Int64(s.bytesReceived), countStyle: .binary)
            statisticsLabel.text = "Bytes sent: \(sent)\nBytes received: \(received)\nPackets sent: \(s.packetsSent)\nPackets received: \(s.packetsReceived)\nHID events injected: \(s.eventsInjected)\nErrors: \(s.errors)"
        } else {
            backendLabel.text = "HID Backend: Daemon not reachable on 127.0.0.1:27016"
            eventLabel.text = "Install crosspointer-input.deb in Sileo so crosspointerd runs continuously in the background."
            ownershipLabel.text = "Input: Mac"
            ownershipLabel.textColor = .secondaryLabel
        }
    }

    @objc private func toggleOwnership() {
        guard let ownershipManager = ownershipManager else { return }
        if ownershipManager.isOwnedByMac {
            ownershipManager.releaseControl()
        } else {
            ownershipManager.requestControl()
        }
    }

    @objc private func resetStats() {
        ownershipManager?.resetStats()
    }
}
