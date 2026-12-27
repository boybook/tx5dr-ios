import SwiftUI

private let stationWebsite = URL(string: "https://tx5dr.com/")!

/// Only the first connection needs the illustration. Layout follows available
/// window space so a narrow iPad window works like a portrait phone.
struct StationWelcome<Nearby: View>: View {
    let scan: () -> Void
    let enterAddress: () -> Void
    let help: () -> Void
    @ViewBuilder let nearby: Nearby
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 630 && typeSize <= .xxLarge
            let short = wide && geometry.size.height < 450
            let compact = geometry.size.height < 610
            let sectionGap: CGFloat = compact ? 20 : (wide ? 40 : 32)
            ScrollView {
                Group {
                    if short {
                        HStack(alignment: .center, spacing: 32) {
                            VStack(spacing: 16) {
                                StationDiagram().padding(.horizontal, 12)
                                introduction
                            }
                            .frame(maxWidth: .infinity)
                            VStack(alignment: .leading, spacing: 12) {
                                stations
                                actions
                            }
                        }
                    } else {
                        VStack(alignment: .leading, spacing: sectionGap) {
                            VStack(spacing: compact ? 12 : 22) {
                                StationDiagram().padding(.horizontal, 12)
                                introduction
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, wide ? 12 : 0)
                            stations
                            actions
                        }
                    }
                }
                .frame(maxWidth: 720)
                .padding(.horizontal, wide ? 28 : 20)
                .padding(.top, short ? 4 : max(12, (geometry.size.height - 540) * 0.32))
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Color(.systemGroupedBackground))
    }

    private var introduction: some View {
        VStack(spacing: 9) {
            Text("Control your radio remotely").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 4) { introductionLine }
                VStack(spacing: 4) { introductionLine }
            }
            .font(.subheadline)
        }
        .multilineTextAlignment(.center).frame(maxWidth: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var introductionLine: some View {
        Text("Connect your radio to a computer and start TX-5DR.")
            .foregroundStyle(.secondary)
        Link(destination: stationWebsite) {
            HStack(spacing: 3) {
                Text("Learn more")
                Image(systemName: "arrow.up.right").fontWeight(.semibold).imageScale(.small).accessibilityHidden(true)
            }
            .fixedSize()
            .contentShape(Rectangle().inset(by: -6))
        }
        .accessibilityIdentifier("learnAboutTX5DR")
    }

    private var stations: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("On this network").font(.subheadline.weight(.medium)).foregroundStyle(.secondary).padding(.leading, 12)
            VStack(spacing: 0) { nearby }
                .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
        }
    }

    private var actions: some View {
        VStack(spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 22) {
                    scanButton
                    addressButton.fixedSize()
                }
                .frame(minWidth: 430)
                VStack(spacing: 6) {
                    scanButton
                    addressButton
                }
            }
            Button("Where is the QR code?", systemImage: "questionmark.circle", action: help)
                .font(.subheadline).foregroundStyle(.secondary)
                .frame(minHeight: 44).accessibilityIdentifier("stationHelp")
        }
        .frame(maxWidth: 530).frame(maxWidth: .infinity)
    }

    private var scanButton: some View {
        Button(action: scan) {
            Label("Scan QR code", systemImage: "qrcode.viewfinder")
                .font(.headline).frame(maxWidth: .infinity, minHeight: 28)
        }
        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
        .accessibilityIdentifier("scanStation")
    }

    private var addressButton: some View {
        Button("Enter address or paste link", action: enterAddress)
            .frame(minHeight: 44).accessibilityIdentifier("enterAddress")
    }
}

/// Fixed proportions keep the cable attached at both ends. Only the
/// connection to the handheld device is wireless.
private struct StationDiagram: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    private let tablet = UIDevice.current.userInterfaceIdiom == .pad
    private let signal = Color(red: 1, green: 0.36, blue: 0.34)
    private var graphite: Color { Color(white: scheme == .dark ? 0.55 : 0.35) }
    private var detail: Color { Color(white: scheme == .dark ? 0.79 : 0.71) }

    var body: some View {
        Color.clear.aspectRatio(3.75, contentMode: .fit).frame(maxWidth: 416)
            .overlay {
                GeometryReader { frame in
                    ZStack {
                        Rectangle().fill(graphite).frame(width: 38, height: 3).position(x: 108, y: 61)
                        radio.position(x: 49, y: 62)
                        computer.position(x: 180, y: 48)
                        Image(systemName: "wifi")
                            .font(.system(size: 24, weight: .semibold))
                            .rotationEffect(.degrees(90))
                            .foregroundStyle(signal)
                            .position(x: 272, y: 48)
                        mobile.position(x: 323, y: 48)
                    }
                    .frame(width: 360, height: 96)
                    .scaleEffect(frame.size.width / 360, anchor: .topLeading)
                }
            }
            // Dim the finished illustration together so overlapping layers stay opaque.
            .compositingGroup()
            .opacity(scheme == .dark && contrast == .standard ? 0.72 : 1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("The radio connects to a computer running TX-5DR. This device connects to that computer over the network.")
    }

    private var radio: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                VStack(spacing: 4) {
                    ForEach(0..<3) { _ in Capsule().frame(width: 7, height: 3) }
                }
                VStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2).frame(width: 34, height: 16)
                    HStack(spacing: 4) {
                        ForEach(0..<3) { _ in Capsule().frame(width: 7, height: 3) }
                    }
                }
                VStack(spacing: 5) {
                    HStack(spacing: 4) {
                        ForEach(0..<3) { _ in Circle().frame(width: 4, height: 4) }
                    }
                    HStack(spacing: 3) {
                        Circle().frame(width: 13, height: 13)
                        Circle().frame(width: 9, height: 9)
                    }
                }
            }
            .foregroundStyle(detail)
            .frame(width: 88, height: 38)
            .background(graphite, in: .rect(cornerRadius: 7))
            HStack(spacing: 47) {
                ForEach(0..<2) { _ in Capsule().fill(graphite).frame(width: 12, height: 3) }
            }
        }
    }

    private var computer: some View {
        VStack(spacing: -1) {
            // The same AppIcon.icon artwork that appears on the Home Screen.
            Image("StationAppIcon").resizable().frame(width: 45, height: 45)
                .clipShape(.rect(cornerRadius: 10, style: .continuous))
                .frame(width: 112, height: 74)
                .background(Color(white: scheme == .dark ? 0.34 : 0.52), in: .rect(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(graphite, lineWidth: 5))
            UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8)
                .fill(detail).frame(width: 138, height: 9)
                .overlay(alignment: .top) { Capsule().fill(graphite.opacity(0.5)).frame(width: 24, height: 2) }
        }
    }

    private var mobile: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(graphite, lineWidth: 3)
            .frame(width: tablet ? 62 : 41, height: 78)
            .overlay(alignment: .top) {
                if !tablet { Capsule().fill(graphite).frame(width: 15, height: 4).padding(.top, 1) }
            }
            .overlay {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: tablet ? 25 : 21, weight: .medium)).foregroundStyle(signal)
            }
    }
}

/// A close-up of the only control the user needs to find. No usable QR code.
struct StationGuide: View {
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let compact = vertical == .compact && typeSize <= .xLarge
        let layout = compact ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(spacing: 12))
        layout {
            HStack(spacing: 14) {
                Image(systemName: "trash").foregroundStyle(.secondary)
                Image(systemName: "link").fontWeight(.bold).foregroundStyle(.tint)
                    .frame(width: 44, height: 36).background(.tint.opacity(0.1), in: .capsule)
                    .overlay(Capsule().stroke(.tint, lineWidth: 2))
                Text(verbatim: "UTC 08:16:00").font(.system(.footnote, design: .monospaced))
                    .padding(8).background(Color(.secondarySystemGroupedBackground), in: .capsule)
            }
            .padding(.vertical, 16).frame(maxWidth: compact ? 224 : .infinity)
            .background(.secondary.opacity(0.09), in: .rect(cornerRadius: 14))
            .dynamicTypeSize(...DynamicTypeSize.large).accessibilityHidden(true)
            Text("On the computer, click the link icon next to the UTC clock. Scan the QR code in Network access.")
                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct StationHelp: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                Section("Where is the QR code?") { StationGuide().padding(.vertical, 6) }
                Section("No link icon or QR code?") {
                    Text("Ask the station administrator for a share link. If the station is set to local access only, the administrator can enable LAN sharing and save the settings.")
                }
                Section {
                    Text("For nearby stations, check that TX-5DR is running and both devices are on the same network.")
                    Text("Some stations may not appear automatically. Enter the station’s web address or paste a share link.")
                    Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                } header: { Text("Station not listed?") } footer: {
                    Text("Allow local network access in Settings to find nearby stations.")
                }
                Section {
                    Link(destination: stationWebsite) {
                        HStack {
                            Label("TX-5DR website", systemImage: "globe")
                            Spacer()
                            Image(systemName: "arrow.up.right").foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                    }
                    .accessibilityIdentifier("stationWebsite")
                } header: {
                    Text("More information")
                } footer: {
                    Text("Learn about TX-5DR, download the desktop app or read the user guide.")
                }
            }
            .navigationTitle("Connection help")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
