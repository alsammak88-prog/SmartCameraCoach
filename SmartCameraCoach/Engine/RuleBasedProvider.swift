import CoreGraphics
import Foundation

/// The engine sits behind one protocol so a Claude-based provider can replace
/// or join the rule-based one later without touching the UI (spec section 6).
protocol SuggestionProvider {
    func suggest(for snapshot: SceneSnapshot) async -> Suggestion
}

/// v1 provider: photography rules on top of sensor data, no network.
struct RuleBasedProvider: SuggestionProvider {

    func suggest(for snapshot: SceneSnapshot) async -> Suggestion {
        Self.build(snapshot)
    }

    // MARK: - Build

    static func build(_ s: SceneSnapshot) -> Suggestion {
        let f = s.frame
        let faces = f.faces
        let mainFace = faces.max(by: { $0.width * $0.height < $1.width * $1.height })
        let subject: CGRect? = mainFace ?? f.subjectRect
        let subjectArea: Double = subject.map { Double($0.width * $0.height) } ?? 0
        let faceWidth = Double(mainFace?.width ?? 0)
        let adv = s.advanced

        // ---- Lens ------------------------------------------------------
        let lensStops: [Double] = s.availableLenses.isEmpty ? [1] : s.availableLenses
        func nearestLens(_ target: Double) -> Double {
            lensStops.min(by: { abs($0 - target) < abs($1 - target) }) ?? 1
        }
        var lens = nearestLens(s.currentZoom)
        var lensReason = tr("Keeps your current lens.", "تبقى العدسة الحالية كما هي.")
        if faces.count == 1 {
            lens = nearestLens(2)
            lensReason = tr("2x gives a flattering perspective for faces. Step back a little if the face gets too big.",
                            "عدسة 2x تعطي منظورا جميلا للوجوه. ارجع خطوة للخلف إذا صار الوجه كبيرا.")
        } else if faces.count >= 2 {
            lens = nearestLens(1)
            lensReason = tr("1x fits a group and keeps faces natural.",
                            "عدسة 1x تناسب أكثر من شخص وتبقي الوجوه طبيعية.")
        } else if subject != nil && subjectArea < 0.012 {
            lens = nearestLens(8)
            lensReason = tr("The subject is small and far away, so 8x brings it closer.",
                            "الهدف صغير وبعيد، فعدسة 8x تقربه.")
        } else if subject != nil && subjectArea < 0.05 {
            lens = nearestLens(4)
            lensReason = tr("The subject is far away, so 4x brings it closer.",
                            "الهدف بعيد، فعدسة 4x تقربه.")
        }
        // Never suggest 0.5x for close faces (distortion).
        if lens < 1 && !faces.isEmpty { lens = nearestLens(1) }

        // ---- Exposure compensation (EV) --------------------------------
        var ev = 0.0
        var evReason = tr("No correction needed.", "ما تحتاج تعديل للتعريض.")
        var backlit = false
        if f.hasSubject, let sl = f.subjectLuma, let bl = f.backgroundLuma {
            let diff = Tuning.lumaGamma * log2(max(bl, 0.02) / max(sl, 0.02))
            if diff > Tuning.backlitStops {
                backlit = true
                ev = min(1.3, 0.7 + (diff - Tuning.backlitStops) * 0.3)
                evReason = tr("The subject is darker than the background, so brightening keeps it visible.",
                              "الهدف أغمق من الخلفية، فرفع التعريض يخليه واضحا.")
            }
        }
        if !backlit {
            if f.clippedFraction > Tuning.clippedThreshold {
                ev = -min(1.0, 0.3 + (f.clippedFraction - Tuning.clippedThreshold) * 8)
                evReason = tr("Some bright areas are burning out, so darkening a little keeps their detail.",
                              "فيه مناطق مضيئة تحترق، فتقليل التعريض يحافظ على تفاصيلها.")
            } else if f.whiteFraction > 0.5 && f.meanLuma > 0.7 {
                ev = min(0.7, 0.3 + (f.whiteFraction - 0.5) * 0.8)
                evReason = tr("Mostly white scenes come out grey, so brightening keeps them white.",
                              "المشاهد البيضاء تطلع رمادية، فرفع التعريض يحافظ على البياض.")
            }
            if s.sceneEV < Tuning.nightEV && ev > 0 { ev = 0 }
        }
        ev = (ev * 10).rounded() / 10

        // ---- Shutter limit ---------------------------------------------
        var allowed = Tuning.handheldFloor(forZoom: lens)
        var shutterReason = tr("Fast enough to avoid hand shake.", "سريع كفاية لتفادي اهتزاز اليد.")
        if f.motion >= Tuning.veryHighMotion {
            allowed = min(allowed, Tuning.veryHighMotionShutter)
            shutterReason = tr("Very fast movement needs a very fast shutter to freeze it.",
                               "الحركة السريعة جدا تحتاج شتر سريع جدا لتجميدها.")
        } else if f.motion >= Tuning.highMotion {
            allowed = min(allowed, Tuning.highMotionShutter)
            shutterReason = tr("Fast movement needs a fast shutter to freeze it.",
                               "الحركة السريعة تحتاج شتر سريع لتجميدها.")
        } else if f.motion >= Tuning.mediumMotion {
            allowed = min(allowed, Tuning.mediumMotionShutter)
            shutterReason = tr("Something is moving, so the shutter is faster than usual.",
                               "فيه شي يتحرك، فالشتر أسرع من المعتاد.")
        }
        if !faces.isEmpty && allowed > Tuning.faceShutter {
            allowed = Tuning.faceShutter
            shutterReason = tr("Faces move a little, so the shutter stays at 1/125 or faster.",
                               "الوجوه تتحرك قليلا، فالشتر يبقى 1/125 أو أسرع.")
        }
        let steadyInLowLight = s.stillSeconds >= Tuning.stillSecondsForTripod
            && s.sceneEV < Tuning.tripodEV && f.motion < 0.1
        if steadyInLowLight {
            allowed = Tuning.tripodAllowed
            shutterReason = tr("The phone is steady in low light, so a slower shutter gathers more light.",
                               "الجوال ثابت والإضاءة قليلة، فشتر أبطأ يجمع ضوء أكثر.")
        }

        // ---- Aperture, ISO and shutter ---------------------------------
        let lightLevel = s.sceneEV - ev               // light the exposure must match
        func isoFor(_ n: Double, _ t: Double) -> Double { 100 * n * n / (t * pow(2, lightLevel)) }

        let stops = s.apertureStops.sorted()
        let mainLens = lens >= 1 && lens <= 2
        let controllable = mainLens && stops.count > 1
        var aperture: Float?
        var apertureReason = tr("This lens has a fixed aperture.", "هذي العدسة فتحتها ثابتة.")
        var n = Double(s.currentAperture)

        if controllable, let widest = stops.first, let narrowest = stops.last {
            let middle = stops[(stops.count - 1) / 2]
            var pick = middle
            apertureReason = tr("A middle opening balances light and sharpness.",
                                "فتحة متوسطة توازن بين الضوء والحدة.")
            let dim = s.sceneEV < Tuning.dimEV
            let closeSubject = faceWidth > Tuning.closeFaceWidth
                || (faces.isEmpty && subjectArea > Tuning.closeSubjectArea && s.sceneEV < Tuning.daylightEV)
            let wideScene = faces.count >= 3
                || s.sceneEV > Tuning.brightEV
                || (faces.isEmpty && s.sceneEV >= Tuning.daylightEV && lens <= 1)
            if dim || f.motion >= Tuning.highMotion && s.sceneEV < Tuning.daylightEV {
                pick = widest
                apertureReason = tr("Low light: the widest opening lets in the most light.",
                                    "إضاءة قليلة: أوسع فتحة تدخل أكثر ضوء.")
            } else if closeSubject {
                pick = widest
                apertureReason = tr("Close subject: a wide opening blurs the background.",
                                    "هدف قريب: الفتحة الواسعة تطمس الخلفية.")
            } else if wideScene {
                pick = narrowest
                apertureReason = tr("Wide or bright scene: a small opening keeps more of it sharp.",
                                    "مشهد واسع أو مضيء: الفتحة الصغيرة تبقي أكثر من المشهد حادا.")
            }
            n = Double(pick)
            aperture = pick
        }

        var t = allowed
        var iso = isoFor(n, t)
        var warning: String?

        // Too much ISO: widen the aperture first.
        if Float(iso) > Tuning.comfortISO && controllable {
            let wider = stops.filter { Double($0) < n }.sorted(by: >)
            for candidate in wider {
                n = Double(candidate)
                aperture = candidate
                iso = isoFor(n, t)
                apertureReason = tr("Widened to keep ISO low in dim light.",
                                    "تم توسيع الفتحة عشان يبقى ISO منخفض.")
                if Float(iso) <= Tuning.comfortISO { break }
            }
        }
        // Still too much: slow the shutter, then warn.
        if Float(iso) > Tuning.hardISO {
            let slowest = steadyInLowLight ? Tuning.tripodSlowest : Tuning.handheldSlowest
            let needed = 100 * n * n / (Double(Tuning.hardISO) * pow(2, lightLevel))
            t = min(max(t, needed), slowest)
            iso = isoFor(n, t)
            warning = tr("Too dark: add light, or rest the phone on a stable surface.",
                         "المكان مظلم: زد الإضاءة أو ثبّت الجوال على سطح ثابت.")
        }
        // Very bright: ISO sits at its minimum and the shutter gets faster instead.
        if Float(iso) < s.isoRange.lowerBound {
            iso = Double(s.isoRange.lowerBound)
            t = 100 * n * n / (iso * pow(2, lightLevel))
        }

        t = snapShutter(t)
        t = min(max(t, s.shutterRange.lowerBound), s.shutterRange.upperBound)
        iso = isoFor(n, t)
        iso = min(max(iso, Double(s.isoRange.lowerBound)), Double(s.isoRange.upperBound))
        iso = iso > 100 ? (iso / 10).rounded() * 10 : iso.rounded()
        if Float(iso) >= s.isoRange.upperBound && warning == nil && Float(isoFor(n, t)) > Tuning.hardISO {
            warning = tr("Too dark: add light, or rest the phone on a stable surface.",
                         "المكان مظلم: زد الإضاءة أو ثبّت الجوال على سطح ثابت.")
        }

        let isoValue = Float(iso)
        let isoReason = tr("The lowest ISO that holds this shutter speed, for less noise.",
                           "أقل ISO يحافظ على سرعة الشتر هذي، لتقليل التشويش.")

        // ---- Chips -----------------------------------------------------
        func extra(_ text: String) -> String { adv ? " (" + text + ")" : "" }
        let sceneText = String(format: "EV %.1f", s.sceneEV)
        var chips: [Suggestion.Chip] = []
        chips.append(.init(id: "lens", value: lensLabel(lens), reason: lensReason + extra(lensLabel(lens))))
        let apertureShown: Float = aperture ?? s.currentAperture
        if apertureShown > 0 {
            chips.append(.init(id: "aperture", value: "f/" + number(Double(apertureShown)),
                               reason: apertureReason + extra(sceneText)))
        }
        chips.append(.init(id: "shutter", value: shutterLabel(t),
                           reason: shutterReason + extra(String(format: "motion %d%%", Int(f.motion * 100)))))
        chips.append(.init(id: "iso", value: "ISO \(Int(isoValue))", reason: isoReason + extra(sceneText)))
        chips.append(.init(id: "ev", value: evLabel(ev), reason: evReason
            + extra(String(format: "clipped %.1f%%", f.clippedFraction * 100))))

        // ---- Tips ------------------------------------------------------
        var tips: [(impact: Int, tip: Suggestion.Tip)] = []
        func add(_ impact: Int, _ id: String, _ text: String, _ reason: String) {
            tips.append((impact, Suggestion.Tip(id: id, text: text, reason: reason)))
        }

        if s.shake > 0.6 {
            add(90, "shake", tr("Hold the phone steady.", "ثبّت الجوال."),
                tr("Moving the phone blurs the whole picture.", "حركة الجوال تخلي الصورة كلها مهزوزة."))
        }
        if backlit {
            add(85, "backlit", tr("The light is behind the subject. Move so it falls on the front or side.",
                                  "الضوء خلف الهدف. تحرك لين يجي الضوء من الأمام أو الجنب."),
                tr("Light from behind turns the subject dark.", "الضوء من الخلف يخلي الهدف غامق."))
        }
        if steadyInLowLight {
            add(75, "steady", tr("Steady in low light: rest the phone on a surface.",
                                 "ثابت والإضاءة قليلة: سند الجوال على سطح."),
                tr("A resting phone can use a slower shutter without blur.",
                   "الجوال المسنود يقدر يستخدم شتر أبطأ بدون اهتزاز."))
        }
        if abs(s.elevationDegrees) < 60 && abs(s.rollDegrees) > Tuning.levelTolerance && abs(s.rollDegrees) < 30 {
            add(80, "level", tr("Straighten the phone.", "عدّل الجوال ليكون مستقيم."),
                tr("A tilted horizon looks accidental.", "الأفق المائل يبان غلط."))
        }
        if f.glareFraction > Tuning.glareFraction && subject != nil {
            add(70, "glare", tr("Shift your angle to avoid the reflection.", "غيّر زاويتك لتفادي الانعكاس."),
                tr("A bright reflection is washing out part of the subject.",
                   "انعكاس ساطع يمسح جزء من الهدف."))
        }
        if mainFace != nil {
            if s.elevationDegrees < -25 {
                add(60, "eye", tr("Bring the phone to eye level (crouch for kids).",
                                  "ارفع الجوال لمستوى العين (انزل للأطفال)."),
                    tr("Shooting people from above shrinks them.", "التصوير من فوق يصغّر الأشخاص."))
            } else if s.elevationDegrees > 25 {
                add(60, "eye", tr("Lower the phone to eye level.", "نزّل الجوال لمستوى العين."),
                    tr("Shooting people from below is not flattering.", "التصوير من تحت ما يبين الشخص بشكل حلو."))
            }
            if let face = mainFace {
                if face.minY < 0.03 {
                    add(55, "headroom", tr("Tilt the phone up a little to leave room above the head.",
                                           "ارفع الجوال شوي لتترك مساحة فوق الراس."),
                        tr("Heads touching the edge look cramped.", "الراس الملاصق للحافة يبان ضيق."))
                } else if face.minY > 0.25 {
                    add(50, "headroom", tr("Tilt the phone down a little: too much space above the head.",
                                           "نزّل الجوال شوي: فيه مساحة كثيرة فوق الراس."),
                        tr("5 to 10% of space above the head looks best.", "مساحة 5 إلى 10% فوق الراس أحلى."))
                }
            }
        } else if f.subjectRect != nil && subjectArea > 0.12 && s.elevationDegrees > -10 && s.sceneEV < Tuning.daylightEV {
            add(35, "tilt", tr("For food and objects, tilt the phone down 30 to 45 degrees.",
                               "للأكل والأشياء، ميّل الجوال للأسفل 30 إلى 45 درجة."),
                tr("A slight angle from above shows the top and the front.",
                   "زاوية خفيفة من فوق تظهر الأعلى والواجهة."))
        }
        if f.backgroundEdgeDensity > Tuning.clutterEdge && subject != nil {
            add(45, "clutter", tr("Move closer or change angle to simplify the background.",
                                  "قرّب أو غيّر الزاوية لتبسيط الخلفية."),
                tr("A busy background pulls attention from the subject.", "الخلفية المزدحمة تشتت عن الهدف."))
        }
        if let rect = subject, abs(Double(rect.midX) - 0.5) < 0.06 && subjectArea < 0.4 {
            add(30, "thirds", tr("Move the subject toward one of the third lines.",
                                 "حرّك الهدف باتجاه أحد خطوط الأثلاث."),
                tr("Off-centre subjects feel more balanced.", "الهدف خارج المنتصف يعطي توازن أكبر."))
        }
        let topTips = tips.sorted(by: { $0.impact > $1.impact }).prefix(Tuning.maxTips).map { $0.tip }

        return Suggestion(lens: lens, aperture: aperture, shutter: t, iso: isoValue, ev: ev,
                          chips: chips, tips: Array(topTips), warning: warning)
    }

    // MARK: - Helpers

    private static func snapShutter(_ t: Double) -> Double {
        Tuning.standardShutters.min(by: { abs(log2($0 / t)) < abs(log2($1 / t)) }) ?? t
    }

    static func number(_ value: Double) -> String {
        String(format: "%g", (value * 100).rounded() / 100)
    }

    static func lensLabel(_ lens: Double) -> String {
        lens < 1 ? "0.5x" : "\(Int(lens))x"
    }

    static func shutterLabel(_ t: Double) -> String {
        if t >= 1 { return String(format: "%.0f s", t) }
        if t >= 0.4 { return "1/2" }
        return "1/\(Int((1 / t).rounded()))"
    }

    static func evLabel(_ ev: Double) -> String {
        if abs(ev) < 0.05 { return "EV 0" }
        return String(format: "EV %+.1f", ev)
    }
}
