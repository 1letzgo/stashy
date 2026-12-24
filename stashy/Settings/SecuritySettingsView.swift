import SwiftUI

struct SecuritySettingsView: View {
    @ObservedObject var securityManager = SecurityManager.shared
    @ObservedObject var appearanceManager = AppearanceManager.shared
    
    @State private var showingSetPasscode = false
    @State private var tempPasscode: String = ""
    @State private var setPasscodeStep: SetPasscodeStep = .initial
    
    private var biometryName: String {
        switch securityManager.biometryType {
        case .faceID: return "FaceID"
        case .touchID: return tr("touch_id")
        default: return tr("biometrics")
        }
    }

    enum SetPasscodeStep {
        case initial, confirm
    }
    
    var body: some View {
        List {
            Section {
                stashyScrollingSectionHeader(tr("app_lock"))
                if securityManager.isPasscodeSet {
                    Button(tr("action_change_passcode")) {
                        resetSetPasscode()
                        showingSetPasscode = true
                    }
                    .stashyGroupedBlockRow(index: 0, count: 3)

                    Button(tr("action_remove_passcode"), role: .destructive) {
                        securityManager.removePasscode()
                    }
                    .stashyGroupedBlockRow(index: 1, count: 3)

                    Toggle(tr("action_use_arg", biometryName), isOn: $securityManager.isBiometricsEnabled)
                        .tint(appearanceManager.tintColor)
                        .disabled(!securityManager.isPasscodeSet)
                        .stashyGroupedBlockRow(index: 2, count: 3)
                } else {
                    Button(tr("action_enable_passcode_lock")) {
                        resetSetPasscode()
                        showingSetPasscode = true
                    }
                    .stashyGroupedSettingsRow()
                }
            }

            if securityManager.isPasscodeSet {
                Section {
                    stashyScrollingSectionHeader(tr("options"))
                    Toggle(tr("auto_lock_on_background"), isOn: $securityManager.autoLockOnBackground)
                        .tint(appearanceManager.tintColor)
                        .stashyGroupedSettingsRow()
                    stashyScrollingSectionFooter(tr("hint_app_will_automatically_lock_whenever"))
                }
            }
        }
        .stashySettingsList()
        .applyAppBackground()
        .stashySettingsDetailChrome(tr("security"))
        .sheet(isPresented: $showingSetPasscode) {
            PasscodeSetupView(isPresented: $showingSetPasscode)
        }
    }
    
    private func resetSetPasscode() {
        tempPasscode = ""
        setPasscodeStep = .initial
    }
}

struct PasscodeSetupView: View {
    @Binding var isPresented: Bool
    @ObservedObject var securityManager = SecurityManager.shared
    @ObservedObject var appearanceManager = AppearanceManager.shared
    
    @State private var passcode: String = ""
    @State private var confirmPasscode: String = ""
    @State private var step: Int = 1 // 1: initial, 2: confirm
    @State private var errorMessage: String?
    @State private var shakeTrigger: Bool = false
    #if os(macOS)
    /// The Mac types the code, as on the passcode screen.
    @FocusState private var takesKeyboard: Bool
    #endif
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 40) {
                VStack(spacing: 12) {
                    Text(step == 1 ? tr("action_set_passcode") : tr("confirm_passcode"))
                        .font(.title2)
                        .fontWeight(.semibold)
                    
                    if let error = errorMessage {
                        Text(error)
                            .foregroundColor(.red)
                            .font(.caption)
                    }
                }
                
                HStack(spacing: 20) {
                    ForEach(0..<4) { index in
                        Circle()
                            .fill(index < (step == 1 ? passcode.count : confirmPasscode.count) ? appearanceManager.tintColor : Color.secondary.opacity(0.3))
                            .frame(width: 15, height: 15)
                    }
                }
                .offset(x: shakeTrigger ? 10 : 0)
                .animation(.default, value: shakeTrigger)
                
                VStack(spacing: 20) {
                    ForEach(0..<3) { row in
                        HStack(spacing: 40) {
                            ForEach(1..<4) { col in
                                let number = row * 3 + col
                                keypadButton(for: "\(number)")
                            }
                        }
                    }
                    HStack(spacing: 40) {
                        Spacer().frame(width: 70, height: 70)
                        keypadButton(for: "0")
                        Button(action: deleteLastDigit) {
                            Image(systemName: "delete.left")
                                .font(.title)
                                .frame(width: 70, height: 70)
                        }
                        .accessibilityLabel(tr("action_delete"))
                    }
                }
                .foregroundColor(.primary)
                
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
            .background(Color.appBackground.ignoresSafeArea())
            .stashyModalSheetChrome(tr("passcode"), onBack: { isPresented = false })
            #if os(macOS)
            .focusable()
            .focused($takesKeyboard)
            .focusEffectDisabled()
            .onKeyPress(phases: [.down, .repeat]) { press in
                if press.key == .delete || press.key == .deleteForward {
                    deleteLastDigit()
                    return .handled
                }
                guard press.modifiers.subtracting([.numericPad, .shift, .capsLock]).isEmpty,
                      press.characters.count == 1,
                      let digit = press.characters.first, ("0"..."9").contains(digit) else {
                    return .ignored
                }
                enterDigit(String(digit))
                return .handled
            }
            .onAppear { DispatchQueue.main.async { takesKeyboard = true } }
            #endif
            .onChange(of: passcode) { _, newValue in
                if step == 1 && newValue.count == 4 {
                    step = 2
                }
            }
            .onChange(of: confirmPasscode) { _, newValue in
                if step == 2 && newValue.count == 4 {
                    if passcode == confirmPasscode {
                        securityManager.setPasscode(passcode)
                        isPresented = false
                    } else {
                        errorMessage = tr("passcodes_do_not_match")
                        shakeTrigger.toggle()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            confirmPasscode = ""
                            passcode = ""
                            step = 1
                            errorMessage = nil
                        }
                    }
                }
            }
        }
    }
    
    private func enterDigit(_ digit: String) {
        if step == 1 {
            if passcode.count < 4 { passcode.append(digit) }
        } else {
            if confirmPasscode.count < 4 { confirmPasscode.append(digit) }
        }
    }

    private func deleteLastDigit() {
        if step == 1 {
            if !passcode.isEmpty { passcode.removeLast() }
        } else {
            if !confirmPasscode.isEmpty { confirmPasscode.removeLast() }
        }
    }

    private func keypadButton(for number: String) -> some View {
        Button(action: { enterDigit(number) }) {
            Text(number)
                .font(.title)
                .frame(width: 70, height: 70)
                .background(Color.secondary.opacity(0.1))
                .clipShape(Circle())
        }
    }
}
