import SwiftUI

/// Profile pictures: 30 pixel-art animals (Assets: Avatars/avatar_01 ... avatar_30), sliced from Christine's sheet.
/// A person's choice is a number 1...30. It goes to the people in their groups inside the sealed member record
/// (`MemberPayload.avatar`); an older build sends none and is shown with initials.
enum Avatars {
    static let count = 30
    static let storageKey = "avatarID"

    static func asset(_ id: Int) -> String { String(format: "avatar_%02d", id) }

    /// A number from another phone: only 1...30 counts.
    static func valid(_ id: Int?) -> Int? { id.flatMap { (1...count).contains($0) ? $0 : nil } }

    /// The picture a person has before choosing: fixed by their id (FNV-1a, the same on every phone and every launch).
    static func defaultID(for seed: String) -> Int {
        var h: UInt32 = 2_166_136_261
        for b in seed.utf8 { h = (h ^ UInt32(b)) &* 16_777_619 }
        return Int(h % UInt32(count)) + 1
    }

    /// My picture: the one I chose, else the default from `seed`, saved the first time so it never changes by itself.
    static func mine(seed: String, defaults: UserDefaults = .standard) -> Int {
        if let v = valid(defaults.object(forKey: storageKey) as? Int) { return v }
        let d = defaultID(for: seed)
        defaults.set(d, forKey: storageKey)
        return d
    }

    static func choose(_ id: Int, defaults: UserDefaults = .standard) {
        guard let v = valid(id) else { return }
        defaults.set(v, forKey: storageKey)
    }

    /// The animal's name, for VoiceOver and the picker.
    static func name(_ id: Int) -> String {
        switch id {
        case 1: tr("hedgehog")
        case 2: tr("golden retriever")
        case 3: tr("tabby cat")
        case 4: tr("fox")
        case 5: tr("rabbit")
        case 6: tr("red panda")
        case 7: tr("otter")
        case 8: tr("penguin")
        case 9: tr("polar bear")
        case 10: tr("wolf")
        case 11: tr("deer")
        case 12: tr("owl")
        case 13: tr("bear")
        case 14: tr("panda")
        case 15: tr("koala")
        case 16: tr("sloth")
        case 17: tr("alpaca")
        case 18: tr("goat")
        case 19: tr("squirrel")
        case 20: tr("beaver")
        case 21: tr("raccoon")
        case 22: tr("skunk")
        case 23: tr("duck")
        case 24: tr("goose")
        case 25: tr("turtle")
        case 26: tr("sea otter")
        case 27: tr("dolphin")
        case 28: tr("whale")
        case 29: tr("octopus")
        case 30: tr("axolotl")
        default: ""
        }
    }

    static func label(_ id: Int) -> String { tr("Profile picture: \(name(id))") }
}

/// A person's picture, or their initial in a colored circle when it is unknown (an older build).
struct PersonAvatar: View {
    let avatar: Int?
    let name: String
    var seed: String = ""
    var size: CGFloat = 40

    private static let palette: [Color] = [Color("WarmGreen"), Color("FlameOrange"), Color("WarmBrown"), .teal, .indigo, .pink]
    private var initial: String { name.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "?" }
    private var color: Color { Self.palette[(Avatars.defaultID(for: seed.isEmpty ? name : seed) - 1) % Self.palette.count] }

    var body: some View {
        Group {
            if let a = Avatars.valid(avatar) {
                Image(Avatars.asset(a)).resizable().interpolation(.none).scaledToFit()
            } else {
                Text(verbatim: initial).font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Circle().fill(color))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

/// The 30 pictures in a grid; a tap saves the choice and closes.
struct AvatarPickerSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    private let columns = [GridItem(.adaptive(minimum: 64), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(tr("The people in your groups see this picture.")).font(.footnote).foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(1...Avatars.count, id: \.self) { id in
                        let chosen = model.myAvatar == id
                        Button {
                            model.chooseAvatar(id)
                            dismiss()
                        } label: {
                            PersonAvatar(avatar: id, name: "", size: 64)
                                .overlay(Circle().stroke(chosen ? Color("WarmGreenText") : .clear, lineWidth: 3))
                                .overlay(alignment: .bottomTrailing) {
                                    if chosen { Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(Color("WarmGreenText"))
                                        .background(Circle().fill(.white)) }
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: Avatars.label(id)))
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                        .accessibilityIdentifier("avatar-\(id)")
                    }
                }
                .padding()
            }
            .background(Theme.page.ignoresSafeArea())
            .navigationTitle(tr("Profile picture"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } } }
        }
    }
}

/// "Profile picture  🦊  Change", for Settings and the join and name steps.
struct AvatarRow: View {
    @EnvironmentObject private var model: AppModel
    @State private var picking = false

    var body: some View {
        Button { picking = true } label: {
            HStack(spacing: 12) {
                PersonAvatar(avatar: model.myAvatar, name: model.displayName, size: 44)
                Text(tr("Profile picture")).foregroundStyle(Theme.text)
                Spacer()
                Text(tr("Change")).foregroundStyle(Theme.accent)
            }
        }
        .accessibilityLabel(Text(verbatim: Avatars.label(model.myAvatar)))
        .accessibilityHint(Text(tr("Change")))
        .accessibilityIdentifier("avatar-row")
        .sheet(isPresented: $picking) { AvatarPickerSheet().environmentObject(model) }
    }
}

extension AppModel {
    /// The seed for my default picture: my iCloud user in shared streaks, else this phone's member id.
    private var avatarSeed: String { data.sharedStreaks.compactMap { $0.pub?.myUserID }.first ?? AppData.meID.uuidString }

    var myAvatar: Int { Avatars.mine(seed: avatarSeed) }

    func chooseAvatar(_ id: Int) {
        Avatars.choose(id)
        objectWillChange.send()
        scheduleSharingSync()                 // my member record carries it to my groups
    }

    /// Another person's picture, from their member record in any of my groups (nil: unknown, an older build).
    func avatar(user: UserID?) -> Int? {
        guard let user else { return nil }
        if data.sharedStreaks.contains(where: { $0.pub?.myUserID == user }) { return myAvatar }
        for s in data.sharedStreaks {
            if let a = s.members.last(where: { $0.userID == user && $0.avatar != nil })?.avatar { return a }
        }
        return nil
    }
}
