import Foundation

enum ActivityKind: String, Codable, CaseIterable, Identifiable {
    // Core activities
    case lift
    case run
    case walk
    case cardio
    case other
    
    // Cycling & wheeled
    case cycling, mountainBiking, spin, cyclingIndoor
    
    // Water sports
    case swimming, surfing, paddleboarding, kayaking, canoeing, rowing, sailing, diving, waterPolo, waterSkiing, wakeboarding
    
    // Mind-body & recovery
    case yoga, hotYoga, pilates, barre, barre3, meditation, stretching, mobility, massageTherapy, percussiveMassage, airCompression, sauna, iceBath
    
    // Dance & gymnastics
    case dance, gymnastics, aerobics, circusArts, cheerleading
    
    // Outdoor & adventure
    case hiking, climbing, rockClimbing, verticalClimber, mountaineering, trailRun, parkour, obstacleCourseRacing
    
    // Winter sports
    case skiing, crossCountrySkiing, snowboarding, iceSkating, iceHockey
    
    // Team sports (ball)
    case basketball, football, americanFootball, soccer, rugby, volleyball, handball, baseball, softball, cricket, lacrosse, fieldHockey, gaelicFootball, hurlingCamogie, australianFootball, ultimateFrisbee, netball, polo
    
    // Racquet/paddle sports
    case tennis, tableTennis, badminton, pickleball, squash, racquetball, padel, paddleTennis
    
    // Combat sports
    case boxing, martialArts, wrestling, fencing, jiuJitsu, kickboxing
    
    // Precision sports
    case golf, discGolf, archery, shooting, pool, bowling
    
    // Fitness equipment & gym
    case elliptical, stairClimber, treadmill, assaultBike, functionalFitness, crossTraining, hiit, strengthTraining, weightlifting, powerlifting, boxFitness, f45Training, berrysBootcamp
    
    // Running variants
    case outdoorRun, intervalRun, indoorRun, trackAndField
    
    // Walking variants
    case indoorWalk, commuting, dogWalking, strollerWalking, strollerJogging
    
    // Strength & conditioning
    case jumpRope, calisthenics
    
    // Equestrian
    case horsebackRiding
    
    // Lifestyle & other
    case gardening, yardWork, caddying, manualLabor, coaching, highStressWork, gaming, stagePerformance, musicalPerformance, publicSpeaking, cooking, cleaning, dedicatedParenting, babywearing, toddlerwearing, watchingSports, spectating, motocross, motorRacing, kiteBoarding, skateboarding
    
    // Recovery & wellness
    case sleep, nap

    var id: String { rawValue }

    var label: String {
        switch self {
        case .lift: return "Lift"
        case .run: return "Run"
        case .walk: return "Walk"
        case .cardio: return "Cardio"
        case .other: return "Other"
        case .cycling: return "Cycling"
        case .mountainBiking: return "Mountain Biking"
        case .spin: return "Spin"
        case .cyclingIndoor: return "Indoor Cycling"
        case .swimming: return "Swimming"
        case .surfing: return "Surfing"
        case .paddleboarding: return "Paddleboarding"
        case .kayaking: return "Kayaking"
        case .canoeing: return "Canoeing"
        case .rowing: return "Rowing"
        case .sailing: return "Sailing"
        case .diving: return "Diving"
        case .waterPolo: return "Water Polo"
        case .waterSkiing: return "Water Skiing"
        case .wakeboarding: return "Wakeboarding"
        case .yoga: return "Yoga"
        case .hotYoga: return "Hot Yoga"
        case .pilates: return "Pilates"
        case .barre: return "Barre"
        case .barre3: return "Barre3"
        case .meditation: return "Meditation"
        case .stretching: return "Stretching"
        case .mobility: return "Mobility"
        case .massageTherapy: return "Massage Therapy"
        case .percussiveMassage: return "Percussive Massage"
        case .airCompression: return "Air Compression"
        case .sauna: return "Sauna"
        case .iceBath: return "Ice Bath"
        case .dance: return "Dance"
        case .gymnastics: return "Gymnastics"
        case .aerobics: return "Aerobics"
        case .circusArts: return "Circus Arts"
        case .cheerleading: return "Cheerleading"
        case .hiking: return "Hiking"
        case .climbing: return "Climbing"
        case .rockClimbing: return "Rock Climbing"
        case .verticalClimber: return "Vertical Climber"
        case .mountaineering: return "Mountaineering"
        case .trailRun: return "Trail Running"
        case .parkour: return "Parkour"
        case .obstacleCourseRacing: return "Obstacle Course Racing"
        case .skiing: return "Skiing"
        case .crossCountrySkiing: return "Cross Country Skiing"
        case .snowboarding: return "Snowboarding"
        case .iceSkating: return "Ice Skating"
        case .iceHockey: return "Ice Hockey"
        case .basketball: return "Basketball"
        case .football: return "Football"
        case .americanFootball: return "American Football"
        case .soccer: return "Soccer"
        case .rugby: return "Rugby"
        case .volleyball: return "Volleyball"
        case .handball: return "Handball"
        case .baseball: return "Baseball"
        case .softball: return "Softball"
        case .cricket: return "Cricket"
        case .lacrosse: return "Lacrosse"
        case .fieldHockey: return "Field Hockey"
        case .gaelicFootball: return "Gaelic Football"
        case .hurlingCamogie: return "Hurling/Camogie"
        case .australianFootball: return "Australian Rules Football"
        case .ultimateFrisbee: return "Ultimate Frisbee"
        case .netball: return "Netball"
        case .polo: return "Polo"
        case .tennis: return "Tennis"
        case .tableTennis: return "Table Tennis"
        case .badminton: return "Badminton"
        case .pickleball: return "Pickleball"
        case .squash: return "Squash"
        case .racquetball: return "Racquetball"
        case .padel: return "Padel"
        case .paddleTennis: return "Paddle Tennis"
        case .boxing: return "Boxing"
        case .martialArts: return "Martial Arts"
        case .wrestling: return "Wrestling"
        case .fencing: return "Fencing"
        case .jiuJitsu: return "Jiu Jitsu"
        case .kickboxing: return "Kickboxing"
        case .golf: return "Golf"
        case .discGolf: return "Disc Golf"
        case .archery: return "Archery"
        case .shooting: return "Shooting"
        case .pool: return "Pool"
        case .bowling: return "Bowling"
        case .elliptical: return "Elliptical"
        case .stairClimber: return "Stair Climber"
        case .treadmill: return "Treadmill"
        case .assaultBike: return "Assault Bike"
        case .functionalFitness: return "Functional Fitness"
        case .crossTraining: return "Cross Training"
        case .hiit: return "HIIT"
        case .strengthTraining: return "Strength Training"
        case .weightlifting: return "Weightlifting"
        case .powerlifting: return "Powerlifting"
        case .boxFitness: return "Box Fitness"
        case .f45Training: return "F45 Training"
        case .berrysBootcamp: return "Barry's"
        case .outdoorRun: return "Outdoor Running"
        case .intervalRun: return "Interval Running"
        case .indoorRun: return "Indoor Running"
        case .trackAndField: return "Track & Field"
        case .indoorWalk: return "Indoor Walking"
        case .commuting: return "Commuting"
        case .dogWalking: return "Dog Walking"
        case .strollerWalking: return "Stroller Walking"
        case .strollerJogging: return "Stroller Jogging"
        case .jumpRope: return "Jump Rope"
        case .calisthenics: return "Calisthenics"
        case .horsebackRiding: return "Horseback Riding"
        case .gardening: return "Gardening"
        case .yardWork: return "Yard Work"
        case .caddying: return "Caddying"
        case .manualLabor: return "Manual Labor"
        case .coaching: return "Coaching"
        case .highStressWork: return "High Stress Work"
        case .gaming: return "Gaming"
        case .stagePerformance: return "Stage Performance"
        case .musicalPerformance: return "Musical Performance"
        case .publicSpeaking: return "Public Speaking"
        case .cooking: return "Cooking"
        case .cleaning: return "Cleaning"
        case .dedicatedParenting: return "Dedicated Parenting"
        case .babywearing: return "Babywearing"
        case .toddlerwearing: return "Toddlerwearing"
        case .watchingSports: return "Watching Sports"
        case .spectating: return "Spectating"
        case .motocross: return "Motocross"
        case .motorRacing: return "Motor Racing"
        case .kiteBoarding: return "Kite Boarding"
        case .skateboarding: return "Skateboarding"
        case .sleep: return "Sleep"
        case .nap: return "Nap"
        }
    }

var icon: String {
        switch self {
        case .lift: return "dumbbell.fill"
        case .run: return "figure.run"
        case .walk: return "figure.walk"
        case .cardio: return "heart.fill"
        case .other: return "figure.mixed.cardio"
        case .cycling, .mountainBiking, .cyclingIndoor: return "bicycle"
        case .spin: return "figure.indoor.cycle"
        case .swimming: return "figure.pool.swim"
        case .waterPolo: return "figure.waterpolo"
        case .surfing: return "figure.surfing"
        case .paddleboarding, .kayaking, .canoeing, .waterSkiing, .wakeboarding, .kiteBoarding: return "figure.pool.swim"
        case .rowing: return "figure.rower"
        case .sailing: return "sailboat.fill"
        case .diving: return "figure.pool.swim"
        case .yoga: return "figure.yoga"
        case .hotYoga: return "figure.yoga"
        case .pilates: return "figure.pilates"
        case .barre, .barre3: return "figure.cooldown"
        case .meditation: return "figure.mind.and.body"
        case .stretching, .mobility: return "figure.cooldown"
        case .massageTherapy, .percussiveMassage: return "figure.mind.and.body"
        case .airCompression: return "lungs.fill"
        case .sauna: return "flame.fill"
        case .iceBath: return "snowflake"
        case .dance: return "figure.dance"
        case .gymnastics: return "figure.gymnastics"
        case .aerobics: return "figure.highintensity.intervaltraining"
        case .circusArts: return "figure.dance"
        case .cheerleading: return "figure.dance"
        case .hiking: return "figure.hiking"
        case .climbing, .rockClimbing, .verticalClimber: return "figure.climbing"
        case .mountaineering: return "figure.hiking"
        case .trailRun: return "figure.run"
        case .parkour: return "figure.highintensity.intervaltraining"
        case .obstacleCourseRacing: return "figure.highintensity.intervaltraining"
        case .skiing: return "figure.skiing.downhill"
        case .crossCountrySkiing: return "figure.skiing.crosscountry"
        case .snowboarding: return "figure.snowboarding"
        case .iceSkating: return "figure.skating"
        case .iceHockey, .fieldHockey, .hurlingCamogie: return "figure.hockey"
        case .basketball: return "basketball.fill"
        case .football, .americanFootball: return "football.fill"
        case .soccer: return "soccerball"
        case .rugby: return "football.fill"
        case .volleyball: return "figure.volleyball"
        case .handball: return "figure.handball"
        case .baseball: return "baseball.fill"
        case .softball: return "baseball.fill"
        case .cricket: return "figure.cricket"
        case .lacrosse: return "figure.lacrosse"
        case .gaelicFootball: return "football.fill"
        case .australianFootball: return "football.fill"
        case .ultimateFrisbee, .discGolf: return "figure.disc.sports"
        case .netball: return "basketball.fill"
        case .polo: return "figure.equestrian.sports"
        case .tennis: return "tennis.racket"
        case .tableTennis: return "figure.table.tennis"
        case .badminton: return "figure.badminton"
        case .pickleball, .squash, .racquetball, .padel, .paddleTennis: return "tennis.racket"
        case .boxing, .kickboxing: return "figure.boxing"
        case .martialArts, .jiuJitsu: return "figure.martial.arts"
        case .wrestling: return "figure.wrestling"
        case .fencing: return "figure.fencing"
        case .golf: return "figure.golf"
        case .archery: return "figure.archery"
        case .shooting: return "scope"
        case .pool: return "circle.grid.cross.fill"
        case .bowling: return "figure.bowling"
        case .elliptical: return "figure.elliptical"
        case .stairClimber: return "figure.stair.stepper"
        case .treadmill: return "figure.walk"
        case .assaultBike: return "bicycle"
        case .functionalFitness: return "figure.strengthtraining.functional"
        case .crossTraining: return "figure.highintensity.intervaltraining"
        case .hiit: return "figure.highintensity.intervaltraining"
        case .strengthTraining: return "figure.strengthtraining.traditional"
        case .weightlifting: return "dumbbell.fill"
        case .powerlifting: return "dumbbell"
        case .boxFitness: return "figure.boxing"
        case .f45Training: return "figure.highintensity.intervaltraining"
        case .berrysBootcamp: return "figure.highintensity.intervaltraining"
        case .outdoorRun: return "figure.run"
        case .intervalRun: return "figure.run"
        case .indoorRun: return "figure.run"
        case .trackAndField: return "figure.run"
        case .indoorWalk: return "figure.walk"
        case .commuting: return "figure.walk"
        case .dogWalking: return "figure.walk"
        case .strollerWalking, .strollerJogging: return "figure.walk"
        case .jumpRope: return "figure.jumprope"
        case .calisthenics: return "figure.strengthtraining.traditional"
        case .horsebackRiding: return "figure.equestrian.sports"
        case .gardening, .yardWork: return "leaf.fill"
        case .caddying: return "figure.golf"
        case .manualLabor: return "hammer.fill"
        case .coaching: return "megaphone.fill"
        case .highStressWork: return "brain.head.profile"
        case .gaming: return "gamecontroller.fill"
        case .stagePerformance, .musicalPerformance: return "music.mic"
        case .publicSpeaking: return "person.wave.2.fill"
        case .cooking: return "frying.pan.fill"
        case .cleaning: return "sparkles"
        case .dedicatedParenting, .babywearing, .toddlerwearing: return "figure.2.arms.open"
        case .watchingSports, .spectating: return "tv.fill"
        case .motocross: return "motorcycle.fill"
        case .motorRacing: return "car.fill"
        case .skateboarding: return "figure.skateboarding"
        case .sleep: return "moon.fill"
        case .nap: return "moon.zzz.fill"
        }
    }

    /// Lifting is entered as sets; everything else by minutes.
    var usesSets: Bool { 
        self == .lift || self == .strengthTraining || self == .weightlifting || self == .powerlifting || self == .calisthenics
    }
}

/// Presentation mapping based on WHOOP's public legacy sport table. The
/// names and IDs are input metadata. Existing identifiers and spelling in saved
/// records is preserved by the importer.
enum ActivityIconRegistry {
    static let sleep = "moon.fill"
    static let nap = "moon.zzz.fill"

    // https://developer.whoop.com/docs/developing/user-data/workout/#whoop-sports
    // Complete mapping of all 122 legacy sport IDs from WHOOP v5.80.2
    private static let importedSports: [(id: Int, name: String, kind: ActivityKind)] = [
        // Core cardio
        (0, "Running", .run),
        (1, "Cycling", .cycling),
        (16, "Baseball", .baseball),
        (17, "Basketball", .basketball),
        (18, "Rowing", .rowing),
        (19, "Fencing", .fencing),
        (20, "Field Hockey", .fieldHockey),
        (21, "Football", .americanFootball),
        (22, "Golf", .golf),
        (24, "Ice Hockey", .iceHockey),
        (25, "Lacrosse", .lacrosse),
        (27, "Rugby", .rugby),
        (28, "Sailing", .sailing),
        (29, "Skiing", .skiing),
        (30, "Soccer", .soccer),
        (31, "Softball", .softball),
        (32, "Squash", .squash),
        (33, "Swimming", .swimming),
        (34, "Tennis", .tennis),
        (35, "Track & Field", .trackAndField),
        (36, "Volleyball", .volleyball),
        (37, "Water Polo", .waterPolo),
        (38, "Wrestling", .wrestling),
        (39, "Boxing", .boxing),
        (42, "Dance", .dance),
        (43, "Pilates", .pilates),
        (44, "Yoga", .yoga),
        (45, "Weightlifting", .weightlifting),
        (47, "Cross Country Skiing", .crossCountrySkiing),
        (48, "Functional Fitness", .functionalFitness),
        (49, "Duathlon", .crossTraining),
        (51, "Gymnastics", .gymnastics),
        (52, "Hiking/Rucking", .hiking),
        (53, "Horseback Riding", .horsebackRiding),
        (55, "Kayaking", .kayaking),
        (56, "Martial Arts", .martialArts),
        (57, "Mountain Biking", .mountainBiking),
        (59, "Powerlifting", .powerlifting),
        (60, "Rock Climbing", .rockClimbing),
        (61, "Paddleboarding", .paddleboarding),
        (62, "Triathlon", .crossTraining),
        (63, "Walking", .walk),
        (64, "Surfing", .surfing),
        (65, "Elliptical", .elliptical),
        (66, "Stairmaster", .stairClimber),
        (70, "Meditation", .meditation),
        (71, "Other", .other),
        (73, "Diving", .diving),
        (74, "Operations - Tactical", .other),
        (75, "Operations - Medical", .other),
        (76, "Operations - Flying", .other),
        (77, "Operations - Water", .other),
        (82, "Ultimate", .ultimateFrisbee),
        (83, "Climber", .verticalClimber),
        (84, "Jumping Rope", .jumpRope),
        (85, "Australian Football", .australianFootball),
        (86, "Skateboarding", .skateboarding),
        (87, "Coaching", .coaching),
        (88, "Ice Bath", .iceBath),
        (89, "Commuting", .commuting),
        (90, "Gaming", .gaming),
        (91, "Snowboarding", .snowboarding),
        (92, "Motocross", .motocross),
        (93, "Caddying", .caddying),
        (94, "Obstacle Course Racing", .obstacleCourseRacing),
        (95, "Motor Racing", .motorRacing),
        (96, "HIIT", .hiit),
        (97, "Spin", .spin),
        (98, "Jiu Jitsu", .jiuJitsu),
        (99, "Manual Labor", .manualLabor),
        (100, "Cricket", .cricket),
        (101, "Pickleball", .pickleball),
        (102, "Inline Skating", .iceSkating),
        (103, "Box Fitness", .boxFitness),
        (104, "Spikeball", .other),
        (105, "Wheelchair Pushing", .other),
        (106, "Paddle Tennis", .paddleTennis),
        (107, "Barre", .barre),
        (108, "Stage Performance", .stagePerformance),
        (109, "High Stress Work", .highStressWork),
        (110, "Parkour", .parkour),
        (111, "Gaelic Football", .gaelicFootball),
        (112, "Hurling/Camogie", .hurlingCamogie),
        (113, "Circus Arts", .circusArts),
        (121, "Massage Therapy", .massageTherapy),
        (123, "Strength Trainer", .strengthTraining),
        (125, "Watching Sports", .watchingSports),
        (126, "Assault Bike", .assaultBike),
        (127, "Kickboxing", .kickboxing),
        (128, "Stretching", .stretching),
        (230, "Table Tennis", .tableTennis),
        (231, "Badminton", .badminton),
        (232, "Netball", .netball),
        (233, "Sauna", .sauna),
        (234, "Disc Golf", .discGolf),
        (235, "Yard Work", .yardWork),
        (236, "Air Compression", .airCompression),
        (237, "Percussive Massage", .percussiveMassage),
        (238, "Paintball", .other),
        (239, "Ice Skating", .iceSkating),
        (240, "Handball", .handball),
        (248, "F45 Training", .f45Training),
        (249, "Padel", .padel),
        (250, "Barry's", .berrysBootcamp),
        (251, "Dedicated Parenting", .dedicatedParenting),
        (252, "Stroller Walking", .strollerWalking),
        (253, "Stroller Jogging", .strollerJogging),
        (254, "Toddlerwearing", .toddlerwearing),
        (255, "Babywearing", .babywearing),
        (258, "Barre3", .barre3),
        (259, "Hot Yoga", .hotYoga),
        (261, "Stadium Steps", .stairClimber),
        (262, "Polo", .polo),
        (263, "Musical Performance", .musicalPerformance),
        (264, "Kite Boarding", .kiteBoarding),
        (266, "Dog Walking", .dogWalking),
        (267, "Water Skiing", .waterSkiing),
        (268, "Wakeboarding", .wakeboarding),
        (269, "Cooking", .cooking),
        (270, "Cleaning", .cleaning),
        (272, "Public Speaking", .publicSpeaking),
    ]

    static func importedKind(sportID: Int?, sportName: String) -> ActivityKind {
        let name = normalized(sportName)
        let nameKind = (name == "track and field" ? ActivityKind.trackAndField : nil)
            ?? (name == "hurling camogie" ? ActivityKind.hurlingCamogie : nil)
            ?? importedSports.first { normalized($0.name) == name }?.kind
            ?? ActivityKind.allCases.first { normalized($0.label) == name }
        if let sportID {
            guard let legacyKind = importedSports.first(where: { $0.id == sportID })?.kind else {
                return .other
            }
            return nameKind ?? legacyKind
        }
        return nameKind ?? .other
    }

    static func detectedIcon(_ kind: String) -> String {
        switch kind {
        case "run": return ActivityKind.run.icon
        case "walk": return ActivityKind.walk.icon
        case "workout": return ActivityKind.lift.icon
        case "cardio": return ActivityKind.cardio.icon
        default: return ActivityKind.other.icon
        }
    }

    private static func normalized(_ name: String) -> String {
        name.replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    var supportsGPS: Bool {
        switch self {
        case .run, .outdoorRun, .trailRun, .intervalRun,
             .walk, .hiking, .cycling, .mountainBiking,
             .crossCountrySkiing, .skiing, .snowboarding,
             .rowing, .sailing, .kayaking, .canoeing,
             .golf, .horsebackRiding, .mountaineering,
             .obstacleCourseRacing, .parkour:
            return true
        default:
            return false
        }
    }

}


// MARK: - Sex (Shared)

enum Sex: String, Codable, Equatable, CaseIterable, Identifiable {
    case male, female, unspecified

    var id: String { rawValue }

    var label: String {
        switch self {
        case .female: return "Female"
        case .male: return "Male"
        case .unspecified: return "Not set"
        }
    }
}

// MARK: - ActivityPickerCategory (Shared)

enum ActivityPickerCategory: String, CaseIterable, Identifiable {
    case all = "ALL"
    case strain = "STRAIN"
    case recovery = "RECOVERY"
    case sleep = "SLEEP"

    var id: String { rawValue }

    private static let recoveryLabels: Set<String> = [
        "acupuncture", "air compression", "air compression (normatec)",
        "breathwork", "bright light therapy", "chiropractor", "cold shower",
        "contrast therapy", "ice bath", "massage", "meditation", "sauna",
        "stretching", "yoga", "breathing", "relaxation", "recovery"
    ]

    func includes(_ activity: ActivityKind) -> Bool {
        let name = activity.label.lowercased()
        switch self {
        case .all: return true
        case .sleep:
            return name == "sleep" || name == "nap"
        case .recovery:
            return Self.recoveryLabels.contains(name)
        case .strain:
            return !Self.sleep.includes(activity) && !Self.recovery.includes(activity)
        }
    }
}