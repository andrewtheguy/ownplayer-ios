//
//  LoginView.swift
//  ownplayer-app
//
//  Created by it3 on 5/1/26.
//

import SwiftUI

struct LoginView: View {
    @ObservedObject var auth: AuthViewModel
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case host
        case serverID
        case password
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    header
                    modePicker
                    fields
                    if let errorMessage = auth.errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    signInButton
                    AppVersionFooter()
                }
                .frame(maxWidth: 480, alignment: .leading)
                .padding(24)
            }
            .navigationTitle("Sign in")
            .background(groupedBackground)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("OwnPlayer")
                .font(.largeTitle.bold())

            Text(auth.mode == .p2p
                 ? "Enter the server's endpoint ID and site password to continue."
                 : "Enter your host and site password to continue.")
                .font(.body)
                .foregroundStyle(.secondary)
        }
    }

    private var modePicker: some View {
        Picker("Connect with", selection: $auth.mode) {
            ForEach(ConnectionMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .disabled(auth.isLoggingIn)
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch auth.mode {
            case .url:
                VStack(alignment: .leading, spacing: 6) {
                    Text("Host")
                        .font(.headline)
                    TextField("Server host", text: $auth.hostText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .host)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .password }
                        .padding(14)
                        .background(secondaryGroupedBackground, in: RoundedRectangle(cornerRadius: 8))
                }
            case .p2p:
                VStack(alignment: .leading, spacing: 6) {
                    Text("Server endpoint ID")
                        .font(.headline)
                    TextField("Endpoint ID", text: $auth.serverIDText)
                        .keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                        .focused($focusedField, equals: .serverID)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .password }
                        .padding(14)
                        .background(secondaryGroupedBackground, in: RoundedRectangle(cornerRadius: 8))
                    Text("The server logs it at startup when it runs with P2P enabled. No server URL is needed.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Password")
                    .font(.headline)
                SecureField("Site password", text: $auth.passwordText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .password)
                    .submitLabel(.go)
                    .onSubmit(submit)
                    .padding(14)
                    .background(secondaryGroupedBackground, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private var signInButton: some View {
        Button(action: submit) {
            Label(signInTitle, systemImage: "arrow.right.circle.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(auth.isLoggingIn)
    }

    private var signInTitle: String {
        guard auth.isLoggingIn else { return "Sign in" }
        return auth.mode == .p2p ? "Connecting" : "Signing in"
    }

    private func submit() {
        focusedField = nil
        Task { await auth.login() }
    }

    private var groupedBackground: Color {
        Color(.systemGroupedBackground)
    }

    private var secondaryGroupedBackground: Color {
        Color(.secondarySystemGroupedBackground)
    }
}

#Preview {
    LoginView(auth: AuthViewModel())
}
