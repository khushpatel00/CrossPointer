//
//  MainViewController.swift
//  CrossPointer iPad
//
//  Main UI for the iPad companion app
//

import UIKit

class MainViewController: UIViewController {
    
    private var statusLabel: UILabel!
    private var connectionLabel: UILabel!
    private var ownershipLabel: UILabel!
    private var eventLabel: UILabel!
    private var statisticsLabel: UILabel!
    private var toggleButton: UIButton!
    
    private var usbManager: IPadUSBManager?
    private var inputManager: IPadInputManager?
    private var ownershipManager: IPadOwnershipManager?
    
    override func viewDidLoad() {
        super.viewDidLoad()
        
        setupUI()
        setupManagers()
    }
    
    private func setupUI() {
        view.backgroundColor = .systemBackground
        
        // Stack view for layout
        let stackView = UIStackView()
        stackView.axis = .vertical
        stackView.spacing = 16
        stackView.alignment = .fill
        stackView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stackView)
        
        NSLayoutConstraint.activate([
            stackView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            stackView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stackView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
        ])
        
        // App title
        let titleLabel = UILabel()
        titleLabel.text = "CrossPointer"
        titleLabel.font = .systemFont(ofSize: 32, weight: .bold)
        titleLabel.textAlignment = .center
        stackView.addArrangedSubview(titleLabel)
        
        let subtitleLabel = UILabel()
        subtitleLabel.text = "iPad Companion v0.1"
        subtitleLabel.font = .systemFont(ofSize: 16)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.textAlignment = .center
        stackView.addArrangedSubview(subtitleLabel)
        
        // Status section
        let statusCard = createCard()
        let statusStack = UIStackView()
        statusStack.axis = .vertical
        statusStack.spacing = 8
        statusCard.addSubview(statusStack)
        statusStack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            statusStack.topAnchor.constraint(equalTo: statusCard.topAnchor, constant: 16),
            statusStack.bottomAnchor.constraint(equalTo: statusCard.bottomAnchor, constant: -16),
            statusStack.leadingAnchor.constraint(equalTo: statusCard.leadingAnchor, constant: 16),
            statusStack.trailingAnchor.constraint(equalTo: statusCard.trailingAnchor, constant: -16),
        ])
        
        let statusTitle = UILabel()
        statusTitle.text = "Connection Status"
        statusTitle.font = .systemFont(ofSize: 18, weight: .semibold)
        statusStack.addArrangedSubview(statusTitle)
        
        connectionLabel = UILabel()
        connectionLabel.text = "Listening for Mac..."
        connectionLabel.font = .systemFont(ofSize: 16)
        connectionLabel.textColor = .secondaryLabel
        statusStack.addArrangedSubview(connectionLabel)
        
        ownershipLabel = UILabel()
        ownershipLabel.text = "Input: Mac"
        ownershipLabel.font = .systemFont(ofSize: 16, weight: .medium)
        ownershipLabel.textColor = .systemGreen
        statusStack.addArrangedSubview(ownershipLabel)
        
        stackView.addArrangedSubview(statusCard)
        
        // Last event
        let eventCard = createCard()
        let eventStack = UIStackView()
        eventStack.axis = .vertical
        eventStack.spacing = 8
        eventCard.addSubview(eventStack)
        eventStack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            eventStack.topAnchor.constraint(equalTo: eventCard.topAnchor, constant: 16),
            eventStack.bottomAnchor.constraint(equalTo: eventCard.bottomAnchor, constant: -16),
            eventStack.leadingAnchor.constraint(equalTo: eventCard.leadingAnchor, constant: 16),
            eventStack.trailingAnchor.constraint(equalTo: eventCard.trailingAnchor, constant: -16),
        ])
        
        let eventTitle = UILabel()
        eventTitle.text = "Last Event"
        eventTitle.font = .systemFont(ofSize: 18, weight: .semibold)
        eventStack.addArrangedSubview(eventTitle)
        
        eventLabel = UILabel()
        eventLabel.text = "Waiting for connection..."
        eventLabel.font = .systemFont(ofSize: 14)
        eventLabel.textColor = .secondaryLabel
        eventLabel.numberOfLines = 3
        eventStack.addArrangedSubview(eventLabel)
        
        stackView.addArrangedSubview(eventCard)
        
        // Statistics
        let statsCard = createCard()
        let statsStack = UIStackView()
        statsStack.axis = .vertical
        statsStack.spacing = 8
        statsCard.addSubview(statsStack)
        statsStack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            statsStack.topAnchor.constraint(equalTo: statsCard.topAnchor, constant: 16),
            statsStack.bottomAnchor.constraint(equalTo: statsCard.bottomAnchor, constant: -16),
            statsStack.leadingAnchor.constraint(equalTo: statsCard.leadingAnchor, constant: 16),
            statsStack.trailingAnchor.constraint(equalTo: statsCard.trailingAnchor, constant: -16),
        ])
        
        let statsTitle = UILabel()
        statsTitle.text = "Statistics"
        statsTitle.font = .systemFont(ofSize: 18, weight: .semibold)
        statsStack.addArrangedSubview(statsTitle)
        
        statisticsLabel = UILabel()
        statisticsLabel.text = "Bytes sent: 0\nBytes received: 0\nPackets sent: 0\nPackets received: 0"
        statisticsLabel.font = .systemFont(ofSize: 14)
        statisticsLabel.textColor = .secondaryLabel
        statisticsLabel.numberOfLines = 0
        statsStack.addArrangedSubview(statisticsLabel)
        
        stackView.addArrangedSubview(statsCard)
        
        // Toggle button
        toggleButton = UIButton(type: .system)
        toggleButton.setTitle("Release to Mac", for: .normal)
        toggleButton.titleLabel?.font = .systemFont(ofSize: 18, weight: .semibold)
        toggleButton.backgroundColor = .systemRed
        toggleButton.setTitleColor(.white, for: .normal)
        toggleButton.layer.cornerRadius = 12
        toggleButton.addTarget(self, action: #selector(toggleOwnership), for: .touchUpInside)
        toggleButton.isEnabled = false
        toggleButton.translatesAutoresizingMaskIntoConstraints = false
        toggleButton.heightAnchor.constraint(equalToConstant: 56).isActive = true
        stackView.addArrangedSubview(toggleButton)
        
        // Info label
        let infoLabel = UILabel()
        infoLabel.text = "Press both Command (⌘) keys on Mac to toggle control"
        infoLabel.font = .systemFont(ofSize: 12)
        infoLabel.textColor = .tertiaryLabel
        infoLabel.textAlignment = .center
        infoLabel.numberOfLines = 0
        stackView.addArrangedSubview(infoLabel)
        
        // Spacer
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .vertical)
        stackView.addArrangedSubview(spacer)
    }
    
    private func createCard() -> UIView {
        let card = UIView()
        card.backgroundColor = .secondarySystemBackground
        card.layer.cornerRadius = 12
        card.translatesAutoresizingMaskIntoConstraints = false
        return card
    }
    
    private func setupManagers() {
        guard let appDelegate = UIApplication.shared.delegate as? AppDelegate else { return }
        
        usbManager = appDelegate.usbManager
        inputManager = appDelegate.inputManager
        ownershipManager = appDelegate.ownershipManager
        
        // Observe changes
        usbManager?.objectWillChange.sink { [weak self] _ in
            self?.updateConnectionStatus()
        }.store(in: &cancellables)
        
        inputManager?.objectWillChange.sink { [weak self] _ in
            self?.updateEventStatus()
        }.store(in: &cancellables)
        
        ownershipManager?.objectWillChange.sink { [weak self] _ in
            self?.updateOwnershipStatus()
        }.store(in: &cancellables)
        
        // Initial update
        updateConnectionStatus()
        updateOwnershipStatus()
        updateEventStatus()
        
        // Start statistics timer
        Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.updateStatistics()
        }
    }
    
    private var cancellables: Set<AnyCancellable> = []
    
    private func updateConnectionStatus() {
        guard let usbManager = usbManager else { return }
        
        DispatchQueue.main.async { [weak self] in
            self?.connectionLabel.text = usbManager.connectionState.description
            
            switch usbManager.connectionState {
            case .connected:
                self?.connectionLabel.textColor = .systemGreen
                self?.toggleButton.isEnabled = true
            case .listening:
                self?.connectionLabel.textColor = .systemYellow
                self?.toggleButton.isEnabled = false
            case .disconnected, .failed:
                self?.connectionLabel.textColor = .systemRed
                self?.toggleButton.isEnabled = false
            }
        }
    }
    
    private func updateOwnershipStatus() {
        guard let ownershipManager = ownershipManager else { return }
        
        DispatchQueue.main.async { [weak self] in
            if ownershipManager.isOwnedByMac {
                self?.ownershipLabel.text = "Input: iPad (controlling)"
                self?.ownershipLabel.textColor = .systemBlue
                self?.toggleButton.setTitle("Release to Mac", for: .normal)
                self?.toggleButton.backgroundColor = .systemRed
            } else {
                self?.ownershipLabel.text = "Input: Mac"
                self?.ownershipLabel.textColor = .systemGreen
                self?.toggleButton.setTitle("Request Control", for: .normal)
                self?.toggleButton.backgroundColor = .systemBlue
            }
        }
    }
    
    private func updateEventStatus() {
        guard let inputManager = inputManager else { return }
        
        DispatchQueue.main.async { [weak self] in
            self?.eventLabel.text = inputManager.lastEventDescription
        }
    }
    
    private func updateStatistics() {
        guard let usbManager = usbManager else { return }
        
        let stats = usbManager.statistics
        let sent = ByteCountFormatter.string(fromByteCount: Int64(stats.bytesSent), countStyle: .binary)
        let received = ByteCountFormatter.string(fromByteCount: Int64(stats.bytesReceived), countStyle: .binary)
        
        DispatchQueue.main.async { [weak self] in
            self?.statisticsLabel.text = "Bytes sent: \(sent)\nBytes received: \(received)\nPackets sent: \(stats.packetsSent)\nPackets received: \(stats.packetsReceived)\nErrors: \(stats.errors)"
        }
    }
    
    @objc private func toggleOwnership() {
        guard let ownershipManager = ownershipManager else { return }
        
        if ownershipManager.isOwnedByMac {
            ownershipManager.handleOwnershipRelease()
        } else {
            ownershipManager.handleOwnershipRequest()
        }
    }
    
    func updateOwnershipStatus(_ granted: Bool) {
        // Called from AppDelegate
        DispatchQueue.main.async { [weak self] in
            self?.updateOwnershipStatus()
        }
    }
}

// Need Combine for publishers
import Combine
