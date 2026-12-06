import SwiftUI

/// The critic's verdict on the last photo, before/after for this session,
/// and progress over time.
struct ReviewSheet: View {
    @ObservedObject var review: ShotReview
    @ObservedObject var style: StyleProfile
    var rating: Bool?
    var onRate: (Bool) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @AppStorage("language") private var language = "en"

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let latest = review.latest {
                        photo(latest, crop: review.critique?.crop ?? CropAdvice.none)
                    }
                    verdict
                    rateRow
                    beforeAfter
                    progress
                }
                .padding(16)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(tr("Photo review", "تقييم الصورة"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("Done", "تم")) { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Parts

    /// The photo, with the suggested crop drawn as a yellow box.
    private func photo(_ image: UIImage, crop: CropAdvice) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity)
            .overlay {
                GeometryReader { geo in
                    if let rect = Self.cropRect(crop) {
                        let r = CGRect(x: rect.minX * geo.size.width, y: rect.minY * geo.size.height,
                                       width: rect.width * geo.size.width, height: rect.height * geo.size.height)
                        Rectangle()
                            .stroke(Color.yellow, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                            .frame(width: r.width, height: r.height)
                            .position(x: r.midX, y: r.midY)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    /// 👍/👎 so the app learns what this user likes.
    private var rateRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("Do you like this photo?")).foregroundStyle(.white.opacity(0.8))
            HStack(spacing: 12) {
                rateButton(liked: true, symbol: "hand.thumbsup.fill")
                rateButton(liked: false, symbol: "hand.thumbsdown.fill")
            }
            Text(style.isActive
                 ? tr("Your taste is guiding the suggestions (\(style.likes.count) liked photos).")
                 : tr("Like \(max(StyleProfile.minLikes - style.likes.count, 0)) more photos and I will learn your taste."))
                .font(.footnote).foregroundStyle(.white.opacity(0.55))
        }
    }

    private func rateButton(liked: Bool, symbol: String) -> some View {
        let chosen = rating == liked
        return Button { onRate(liked) } label: {
            Image(systemName: symbol)
                .font(.title2)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(chosen ? Color.yellow : Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(chosen ? .black : .white)
        }
        .accessibilityLabel(liked ? "Like" : "Dislike")
    }

    @ViewBuilder
    private var verdict: some View {
        if review.isWorking {
            HStack(spacing: 8) {
                ProgressView().tint(.yellow)
                Text(tr("The critic is looking…", "الناقد يشوف الصورة…"))
                    .foregroundStyle(.white.opacity(0.8))
            }
        } else if let c = review.critique {
            VStack(alignment: .leading, spacing: 10) {
                scoreLine(c.score)
                ForEach(c.strengths, id: \.self) { line in
                    Label(line, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
                ForEach(c.weaknesses, id: \.self) { line in
                    Label(line, systemImage: "exclamationmark.circle.fill").foregroundStyle(.orange)
                }
                Label(c.nextTime, systemImage: "lightbulb.fill")
                    .foregroundStyle(.yellow)
                if c.crop != .none {
                    Text(tr("The dashed box is a better crop.", "المربع المنقط قصّة أحسن للصورة."))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .font(.subheadline.weight(.semibold))
        } else if let s = review.appleScore {
            VStack(alignment: .leading, spacing: 6) {
                scoreLine(s)
                Text(tr("Turn on Apple Intelligence for a full critique.",
                        "شغّل Apple Intelligence عشان يطلع لك نقد كامل."))
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
    }

    private func scoreLine(_ score: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text("\(score)")
                .font(.system(size: 40, weight: .bold, design: .rounded))
                .foregroundStyle(.yellow)
            Text("/ 10")
                .font(.headline)
                .foregroundStyle(.white.opacity(0.6))
        }
    }

    @ViewBuilder
    private var beforeAfter: some View {
        if let first = review.first, let latest = review.latest, first !== latest {
            VStack(alignment: .leading, spacing: 8) {
                Text(tr("Before and after", "قبل وبعد"))
                    .font(.headline)
                HStack(spacing: 8) {
                    labelled(first, tr("First shot", "أول لقطة"))
                    labelled(latest, tr("Last shot", "آخر لقطة"))
                }
            }
        }
    }

    private func labelled(_ image: UIImage, _ title: String) -> some View {
        VStack(spacing: 4) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 8))
            Text(title)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.7))
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var progress: some View {
        if review.history.count >= 2 {
            let recent = Array(review.history.suffix(20))
            VStack(alignment: .leading, spacing: 8) {
                Text(tr("Your progress", "تقدّمك"))
                    .font(.headline)
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(recent) { entry in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.yellow.opacity(0.85))
                            .frame(height: CGFloat(entry.score) * 8)
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 80, alignment: .bottom)
                if let avg = review.average {
                    Text(tr("Average of \(review.history.count) photos: ", "معدل \(review.history.count) صورة: ")
                         + String(format: "%.1f / 10", avg))
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
        }
    }

    /// The suggested crop in normalised coordinates of the photo.
    static func cropRect(_ crop: CropAdvice) -> CGRect? {
        switch crop {
        case .none: return nil
        case .tighter: return CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        case .trimBottom: return CGRect(x: 0, y: 0, width: 1, height: 0.82)
        case .trimTop: return CGRect(x: 0, y: 0.18, width: 1, height: 0.82)
        case .trimLeft: return CGRect(x: 0.18, y: 0, width: 0.82, height: 1)
        case .trimRight: return CGRect(x: 0, y: 0, width: 0.82, height: 1)
        }
    }
}
