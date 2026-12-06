import SwiftUI

struct OptionsSheet: View {
    let model: AppModel
    let plan: ShotPlan
    private let nums = ["①", "②", "③", "④"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                AlphaAvatar(size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Alpha's \(plan.options.count) \(plan.options.count == 1 ? "way" : "ways") to shoot").font(.headline)
                        Text(plan.fromClaude ? "Claude" : "On-device").font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(plan.fromClaude ? Color.cyan.opacity(0.25) : Color.orange.opacity(0.25)))
                            .foregroundStyle(plan.fromClaude ? Color.cyan : Color.orange)
                    }
                    Text("For \(plan.subject). Try each one and shoot a few.").font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Button { model.startGuide(plan.options[plan.best]) } label: {
                    Image(systemName: "chevron.down").frame(width: 40, height: 40)
                }.foregroundStyle(.white)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(plan.options.enumerated()), id: \.element.id) { i, o in
                        Button { model.startGuide(o) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Group {
                                    if let t = model.thumbs[o.id] { Image(uiImage: t).resizable().scaledToFill() } else { Color.white.opacity(0.08) }
                                }
                                .frame(width: 132, height: 176).clipShape(RoundedRectangle(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(i == plan.best ? Color.cyan : .clear, lineWidth: 2))
                                Text("\(nums[min(i, 3)]) \(o.cut?.name ?? o.title)").font(.footnote.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                                Text(String(format: "%.1f× · %@%@", model.optionZoom(o), o.place?.name ?? o.ruleName, i == plan.best ? " · Alpha's pick" : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(width: 132)
                        }
                        .foregroundStyle(.white)
                    }
                }
            }
            Text(noteText).font(.footnote).foregroundStyle(.white.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .padding(.bottom, 20)
        .background(UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24).fill(Color(red: 0.09, green: 0.086, blue: 0.1)))
        .ignoresSafeArea(edges: .bottom)
    }

    private var noteText: String {
        var parts: [String] = []
        if plan.distanceAction != "ok" && plan.distanceMeters > 0.2 {
            parts.append(String(format: "Tip: %@ about %.1f m. %@", plan.distanceAction == "step_back" ? "step back" : "move closer", plan.distanceMeters, plan.distanceTip))
        }
        parts.append("Filter: \(FilterLibrary.byId(plan.filterId).name). \(plan.filterWhy)")
        if abs(plan.exposureBias) >= 0.1 {
            parts.append(String(format: "Exposure %@%.1f%@", plan.exposureBias > 0 ? "+" : "−", abs(plan.exposureBias),
                                plan.exposureWhy.isEmpty ? "" : ": \(plan.exposureWhy)"))
        }
        if !plan.note.isEmpty { parts.append(plan.note) }
        return parts.joined(separator: "  ·  ")
    }
}

struct FilterPanel: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Camera filter").font(.headline)
                Spacer()
                Button { model.showStrip = false } label: { Image(systemName: "chevron.down").frame(width: 36, height: 36) }
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(FilterLibrary.families, id: \.id) { fam in
                        Button(fam.name) { model.family = fam.id }
                            .font(.footnote.weight(.semibold)).padding(.horizontal, 12).frame(height: 30)
                            .background(Capsule().fill(model.family == fam.id ? Color.white : .clear))
                            .foregroundStyle(model.family == fam.id ? .black : .secondary)
                    }
                }.padding(.horizontal, 12)
            }
            FilterChips(selected: model.autoFilter ? "" : model.filterId, pick: model.alphaPick, family: model.family,
                        showAuto: true, autoOn: model.autoFilter, autoName: model.filter.name,
                        onAuto: { model.setAutoFilter(true) }) { id in
                model.chooseFilter(id)
            }
            HStack(spacing: 10) {
                Text("Strength").font(.caption).foregroundStyle(.secondary)
                Slider(value: $model.amount, in: 0...1).tint(.white)
                Text("\(Int(model.amount * 100))").font(.caption.monospacedDigit()).frame(width: 30, alignment: .trailing)
            }.padding(.horizontal, 16)
            Text(model.autoFilter ? "Auto: Alpha picks the filter for each scene. With your Claude key, Alpha chooses again when you compose." : "Tap Auto to let Alpha choose for every scene.")
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 12)
        .padding(.bottom, 30)
        .background(UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24).fill(Color(red: 0.09, green: 0.086, blue: 0.1)))
        .ignoresSafeArea(edges: .bottom)
    }
}

struct FilterChips: View {
    let selected: String
    var pick: String? = nil
    var family = "all"
    var showAuto = false
    var autoOn = false
    var autoName = ""
    var onAuto: () -> Void = {}
    let onPick: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                if showAuto {
                    Button(action: onAuto) {
                        VStack(spacing: 4) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 14).fill(Color(red: 0.07, green: 0.19, blue: 0.24)).frame(width: 64, height: 64)
                                AlphaAvatar(size: 34)
                            }
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(autoOn ? Color.yellow : .clear, lineWidth: 2))
                            Text("Auto").font(.system(size: 11, weight: autoOn ? .semibold : .regular)).lineLimit(1)
                        }
                        .frame(width: 70)
                    }
                    .foregroundStyle(autoOn ? .white : .secondary)
                }
                ForEach(FilterLibrary.all.filter { family == "all" || $0.family == family || $0.id == "original" }) { f in
                    Button { onPick(f.id) } label: {
                        VStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 14)
                                .fill(LinearGradient(colors: [f.swatch.0, f.swatch.1], startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(width: 64, height: 64)
                                .overlay(RoundedRectangle(cornerRadius: 14).stroke(f.id == selected ? Color.yellow : .clear, lineWidth: 2))
                                .overlay(alignment: .topTrailing) {
                                    if f.id == pick {
                                        Text("α pick").font(.system(size: 9, weight: .heavy)).padding(.horizontal, 5).padding(.vertical, 2)
                                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.cyan)).foregroundStyle(Color(red: 0, green: 0.15, blue: 0.2))
                                            .offset(x: 4, y: -4)
                                    }
                                }
                            Text(f.name).font(.system(size: 11, weight: f.id == selected ? .semibold : .regular)).lineLimit(1)
                        }
                        .frame(width: 70)
                    }
                    .foregroundStyle(f.id == selected ? .white : .secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
        }
    }
}
