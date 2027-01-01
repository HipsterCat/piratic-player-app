import Foundation
import os

/// What a crew member did, in the few trades a viewer knows. TMDB has some 1400 job names
/// (`/configuration/jobs`), down to «Second Assistant "B" Camera»; each falls into one of
/// these, so none reaches the screen in TMDB's English («Choreographer», Sasha 2027-01-01).
/// The app words them; a job no rule knows is `crew`.
public enum CrewTrade: String, Sendable, CaseIterable {
  case inMemory, translator, thanks, assistantDirector, assistantCamera, assistantEditor, stunts,
       assistant, fightDirector, choreographer, intimacy, motionCapture, double, puppeteer,
       storyboard, characterDesign, costumeDesign, makeUp, hair, casting, setDecorator, costumer,
       props, composer, soundDesign, voiceDirector, coach, singer, songs, conductor, musician,
       musicEditor, effectsSupervisor, animator, specialEffects, visualEffects, producer, colorist,
       editor, stillPhotographer, cameraOperator, grip, lighting, productionDesign, artist,
       construction, secondUnit, scriptSupervisor, director, location, accountant, publicist,
       animals, transport, catering, medic, consultant, productionManager, production, crew

  public init(job: String) {
    if let known = Self.known.withLock({ $0[job] }) {
      self = known
      return
    }
    let text = job.lowercased()
    let range = NSRange(text.startIndex..., in: text)
    self = Self.rules.first { $0.pattern.firstMatch(in: text, range: range) != nil }?.trade ?? .crew
    let found = self
    Self.known.withLock { $0[job] = found }
  }

  /// Jobs already looked up: a filmography asks again on every page of the listing.
  private static let known = OSAllocatedUnfairLock<[String: CrewTrade]>(initialState: [:])

  private static let rules: [(trade: CrewTrade, pattern: NSRegularExpression)] = patterns.map {
    // Literals below, each compiled by `CrewTradeTests`.
    // swiftlint:disable:next force_try
    ($0.0, try! NSRegularExpression(pattern: $0.1))
  }

  /// The first match wins, so an assistant is never taken for the trade they assist.
  private static let patterns: [(CrewTrade, String)] = [
    (.inMemory, #"in memory of"#),
    (.translator, #"translator|subtitler"#),
    (.thanks, #"thanks"#),
    (.assistantDirector, #"(assistant|associate)( unit| series| stage)? director(?! of)|dga trainee|^(series )?direction cooperation"#),
    (.assistantCamera, #"(assistant|apprentice).*(camera|photography)|camera (intern|trainee|loader)|camera.*production assistant|focus puller|clapper loader"#),
    (.assistantEditor, #"^(?!.*(sound|music|dialogue|visual)).*(assistant|apprentice).*editor|editorial (production )?assistant"#),
    (.stunts, #"stunt"#),
    (.assistant, #"assistant|trainee|intern\b|apprentice|runner|helping hand"#),
    (.fightDirector, #"fight|martial arts|action (director|supervisor|designer)|wrestling"#),
    (.choreographer, #"choreograph|movement"#),
    (.intimacy, #"intimacy"#),
    (.motionCapture, #"motion actor|motion capture"#),
    (.double, #"acting double|stand in|fire performer"#),
    (.puppeteer, #"puppet"#),
    (.storyboard, #"storyboard|art board"#),
    (.characterDesign, #"(character|creature|monster).*design|character art"#),
    (.costumeDesign, #"(costume|wardrobe|shoe) design|costume illustrator|fashion stylist"#),
    (.makeUp, #"make-?up|prosthetic|tattoo|contact lens|facial"#),
    (.hair, #"\bhair|wig|barber"#),
    (.casting, #"casting"#),
    (.setDecorator, #"set dress|set decorat|on-set dresser|decorator|floral|greens"#),
    (.costumer, #"costume|wardrobe|dresser|seamstress|tailor|ager/dyer|alterations|^maker$|draper|textile"#),
    (.props, #"\bprops?\b|propmaker|propsman|property|weapon|armor|gun wrangler|master at arms"#),
    (.composer, #"composer|^additional music$"#),
    (.soundDesign, #"sound|\badr\b|foley|boom|\bmix|mixer|audio|dialogue (editor|supervisor)|dolby|scoring|recording|score engineer|looper?|loop group"#),
    (.voiceDirector, #"voice director"#),
    (.coach, #"coach|tutor|studio teacher|dialect"#),
    (.singer, #"vocals|singer|song performance"#),
    (.songs, #"^songs$|lyricist"#),
    (.conductor, #"conductor|orchestra leader|choirmaster"#),
    (.musician, #"^musician$|orchestra|keyboard"#),
    (.musicEditor, #"music|score"#),
    (.effectsSupervisor, #"(visual effects|digital effects|cgi?|^effects) supervisor"#),
    (.animator, #"^(?!.*(producer|animatronic)).*(animat|in-between)"#),
    (.specialEffects, #"^(?!.*producer).*(special effects|special creature|pyrotechn|animatronic)"#),
    (.visualEffects, #"^(?!.*producer).*(visual effects|digital effects|cgi?\b|composit|matte|roto|previs|pre-visual|modell?ing|modeller|3d(?!.*(editor|colorist))|2d|creature|layout|shading|generalist|environment (art|build|frame|super|tech)|simulation|stereoscopic (coord|super|tech)|matchmove|effects|smoke artist|cloth|pipeline|technical director|image scientist|imaging science)"#),
    (.producer, #"producer"#),
    (.colorist, #"color(ist| timer| grading)|digital intermediate"#),
    (.editor, #"^(?!.*(story|script|commissioning)).*(editor\b|editing|editorial)|negative cutter"#),
    (.stillPhotographer, #"still|set photographer|bts photographer|department photography"#),
    (.cameraOperator, #"camera|photography|cinematograph|steadi?ca?y?m|videograph|videojournalist|(arm|jib|crane|phantom|drone) operator|lighting camera|second unit cinema|drone pilot|footage$"#),
    (.grip, #"\bgrip"#),
    (.lighting, #"light|gaffer|electric|rigg|generator"#),
    (.productionDesign, #"production design|^art direct|art director|set designer|set design"#),
    (.artist, #"artist|illustrat|painter|sculptor|designer|design|graphic|typograph|pixel art|background art|conceptual|comic|color script|art (department|consult|coord|fabric)|draughts|creative director"#),
    (.construction, #"construct|carpenter|plaster|welder|set builder|stagehand|machinist|set gangboss|leadman|standby|swing"#),
    (.secondUnit, #"^second unit$"#),
    (.scriptSupervisor, #"script (supervisor|coordinator)|continuity"#),
    (.director, #"^(?!.*(operations|communications|sponsor|production)).*director"#),
    (.location, #"location"#),
    (.accountant, #"account|payroll|financ|controller"#),
    (.publicist, #"public|advertis"#),
    (.animals, #"animal|horse|(?<!data )(?<!child )(?<!vehicles )wrangler"#),
    (.transport, #"driver|transport|vehicle|picture car|pilot|aerial|marine"#),
    (.catering, #"chef|cater|craft service"#),
    (.medic, #"medic$|health"#),
    (.consultant, #"consult|advis|research"#),
    (.productionManager, #"(production|unit|general) manager|production director|head of production"#),
    (.production, #"produc|casting|unit|manager|coordinator|executive|planning|post"#),
  ]
}
