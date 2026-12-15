import SwiftUI

// List editor of a movie or a series of TMDB (the tracked titles of components/Scoring.svelte): status, episode counted
// across the seasons, score and custom lists. Saved on this device (LibraryStore), with or without an account. Anime
// have theirs in BrowseListEditor.swift.

@MainActor
struct LibraryListEditor: View {
  let media: Media
  @Environment(\.dismiss) private var dismiss
  @State private var status: ListStatus?
  @State private var progress: Int
  @State private var score: Double
  @State private var chosenLists: [String]
  @State private var newList = ""
  /// The title is on the list ("Delete" takes it off).
  private let isOnList: Bool
  private let seasons: [SeasonCount]
  /// Number of episodes, nil when it is unknown.
  private let total: Int?
  /// Score of the entry when the editor opened: a tracker can give a half point, kept while the slider is not moved.
  private let initialScore: Double

  init(media: Media) {
    self.media = media
    let entry = LibraryStore.shared.entry(of: media)
    isOnList = entry?.status != nil
    seasons = entry?.seasons ?? []
    let known = entry?.total ?? 0
    let count = known > 0 ? known : AnimeHelpers.maxEpisode(media)
    total = count > 0 ? count : nil
    initialScore = entry?.score ?? 0
    _status = State(initialValue: entry?.status)
    _progress = State(initialValue: entry?.status == nil ? 0 : entry?.progress ?? 0)
    // A favourite or a title of a custom list can be rated without being on the list.
    _score = State(initialValue: (entry?.score ?? 0).rounded())
    _chosenLists = State(initialValue: entry?.lists ?? [])
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          Text(BrowseMediaInfo.title(media))
            .font(.headline)
        }
        statusSection
        if !media.isMovie {
          episodeSection
        }
        scoreSection
        listsSection
        if isOnList {
          deleteSection
        }
      }
      .navigationTitle("List Editor")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          // Esc closes the editor only (see BrowseListEditor).
          Button("Cancel") { dismiss() }
            .keyboardShortcut(.cancelAction)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") { save() }
        }
      }
    }
    .presentationDetents([.medium, .large])
    .preferredColorScheme(.dark)
  }

  private var statusSection: some View {
    Section("Status") {
      Picker("Status", selection: $status) {
        if status == nil {
          Text("Not on List").tag(ListStatus?.none)
        }
        ForEach(BrowseListEditor.statusOrder, id: \.self) { value in
          Text(LibraryLogic.statusName(value)).tag(ListStatus?.some(value))
        }
      }
      .pickerStyle(.menu)
    }
  }

  private var episodeSection: some View {
    Section {
      HStack {
        TextField("Episode", value: $progress, format: .number)
          .keyboardType(.numberPad)
          .onChange(of: progress) { _, newValue in
            progress = clamped(newValue)
          }
        Text("/ " + (total.map { String($0) } ?? "?"))
          .foregroundStyle(BrowsePalette.muted)
        Stepper("Episode", value: $progress, in: 0...(total ?? 99_999))
          .labelsHidden()
      }
    } header: {
      Text("Episode")
    } footer: {
      if let place = LibraryLogic.seasonEpisode(seasons, progress) {
        Text("Season \(place.season), episode \(place.number)")
      }
    }
  }

  private var scoreSection: some View {
    Section("Your Score") {
      Slider(value: $score, in: 0...10, step: 1)
      HStack(spacing: 6) {
        Spacer()
        if savedScore != 0 {
          Text(LibraryStore.scoreText(savedScore))
            .fontWeight(.bold)
            .underline()
          Text("/ 10")
        }
        Text(BrowseListEditor.scoreName(Int(score)))
          .foregroundStyle(BrowsePalette.muted)
        Spacer()
      }
    }
  }

  private var listsSection: some View {
    Section("My Lists") {
      ForEach(LibraryStore.shared.lists, id: \.self) { name in
        listRow(name)
      }
      HStack {
        TextField("New list", text: $newList)
          .submitLabel(.done)
          .onSubmit { addList() }
        Button {
          addList()
        } label: {
          Image(systemName: "plus")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Create the list")
        .disabled(newList.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
  }

  private func listRow(_ name: String) -> some View {
    let isChosen = chosenLists.contains(name)
    return Button {
      if isChosen {
        chosenLists.removeAll { $0 == name }
      } else {
        chosenLists.append(name)
      }
    } label: {
      HStack {
        Text(name)
          .foregroundStyle(Color.primary)
          .lineLimit(1)
        Spacer(minLength: 8)
        if isChosen {
          Image(systemName: "checkmark")
        }
      }
      .contentShape(Rectangle())
    }
    .accessibilityAddTraits(isChosen ? .isSelected : [])
  }

  private var deleteSection: some View {
    Section {
      Button(role: .destructive) {
        LibraryStore.shared.removeEntry(media)
        dismiss()
      } label: {
        Text("Delete")
          .frame(maxWidth: .infinity)
      }
    }
  }

  private var savedScore: Double {
    score == initialScore.rounded() ? initialScore : score
  }

  private func clamped(_ value: Int) -> Int {
    min(max(value, 0), total ?? 99_999)
  }

  /// The list typed in the field, created unless it exists, and chosen for this title.
  private func addList() {
    let typed = LibraryLogic.cleanListName(newList)
    newList = ""
    if typed.isEmpty { return }
    let store = LibraryStore.shared
    let name = LibraryLogic.existingList(typed, in: store.lists) ?? store.createList(typed)
    if !name.isEmpty && !chosenLists.contains(name) { chosenLists.append(name) }
  }

  private func save() {
    addList()
    // An episode typed without choosing a status: the title is being watched.
    let episode = clamped(progress)
    let saved: ListStatus? = status ?? (!media.isMovie && episode > 0 ? .current : nil)
    let rating = savedScore
    let lists = chosenLists
    let target = media
    Task { @MainActor in
      await LibraryStore.shared.editEntry(target) { entry in
        entry.status = saved
        entry.score = rating
        entry.lists = lists
        if !target.isMovie { entry.progress = episode }
      }
    }
    dismiss()
  }
}
