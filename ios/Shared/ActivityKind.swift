import Foundation

// MARK: - ActivityKind (Shared between iOS and watchOS)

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
        case .trailRun: return "Trail Run"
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
        case .australianFootball: return "Australian Football"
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
        case .berrysBootcamp: return "Berry's Bootcamp"
        case .outdoorRun: return "Outdoor Run"
        case .intervalRun: return "Interval Run"
        case .indoorRun: return "Indoor Run"
        case .trackAndField: return "Track & Field"
        case .indoorWalk: return "Indoor Walk"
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
        case .run, .outdoorRun, .trailRun, .intervalRun, .indoorRun, .trackAndField:
            return "figure.run"
        case .walk, .indoorWalk, .commuting, .dogWalking, .strollerWalking, .strollerJogging, .hiking:
            return "figure.walk"
        case .cycling, .mountainBiking, .spin, .cyclingIndoor:
            return "figure.outdoor.cycle"
        case .swimming, .surfing, .paddleboarding, .kayaking, .canoeing, .rowing, .sailing, .diving, .waterPolo, .waterSkiing, .wakeboarding:
            return "figure.pool.swim"
        case .lift, .strengthTraining, .weightlifting, .powerlifting, .calisthenics:
            return "dumbbell.fill"
        case .cardio, .hiit, .crossTraining, .functionalFitness, .assaultBike, .elliptical, .stairClimber, .treadmill:
            return "heart.fill"
        case .yoga, .hotYoga, .pilates, .barre, .barre3, .stretching, .mobility, .meditation:
            return "figure.mind.and.body"
        case .sleep, .nap:
            return "bed.double.fill"
        default:
            return "figure.mixed.cardio"
        }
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