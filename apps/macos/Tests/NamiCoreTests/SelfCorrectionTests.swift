import Foundation
import Testing
@testable import NamiCore

private struct FixedOutput: TextProcessor {
    var identifier = "test"
    var output: String
    func prepare() async throws {}
    func process(_ request: CleanupRequest) async throws -> String { output }
}

private let corrections: [(language: String, raw: String, cleaned: String)] = [
    ("en", "Let's schedule a meeting for 2 pm, sorry, for 6 pm.", "Let's schedule a meeting for 6 pm."),
    ("en", "Can you send the quarterly numbers to the whole finance team before the end of the day, no wait, scratch that, just send them to Anna.",
     "Just send them to Anna."),
    ("en", "We should book the big conference room on the third floor for the whole design team, I mean, book a call instead.",
     "Book a call instead."),
    ("en", "Remember to back up the database and retain the logs. Actually no, what I would not like is",
     "What I would not like is."),
    ("en", "Book a table for four people at the Italian place downtown tomorrow night, no, sorry, for two.",
     "Book a table for two."),
    ("ru", "Напомни мне завтра утром позвонить в банк и узнать про перевод денег на счёт, нет, то есть, просто напиши Ане.",
     "Просто напиши Ане."),
    ("ru", "Давай встретимся в два, извини, в шесть.", "Давай встретимся в шесть."),
    ("ru", "Закажи столик в итальянском ресторане на восемь человек на завтрашний вечер, в смысле, на двоих.",
     "Закажи столик на двоих."),
    ("fr", "Envoie le rapport complet à toute l'équipe de direction avant la réunion de demain matin, pardon, je veux dire, envoie-le seulement à Claire.",
     "Envoie-le seulement à Claire."),
    ("fr", "On se voit à quatorze heures, enfin non, à dix-huit heures.", "On se voit à dix-huit heures."),
    ("fr", "Il faut acheter du pain du lait des œufs et du fromage pour ce soir, non, juste du pain.", "Juste du pain."),
]

@Test func selfCorrectionsPassTheTruncationGuardInEnglishRussianAndFrench() async throws {
    for (language, raw, cleaned) in corrections {
        #expect(CleanupOutput.rejectionReason(cleaned, original: raw) == nil, "\(language): \(raw)")
        let result = try await CleanupRunner(processor: FixedOutput(output: cleaned))
            .run(CleanupRequest(rawText: raw, language: language))
        #expect(result.outcome == .cleaned && result.text == cleaned, "\(language): \(raw)")
    }
}

@Test func truncationGuardStillRejectsDroppedTextAndInventedAnswers() {
    let rejected: [(raw: String, output: String)] = [
        ("um can you check the Nami deployment I think I think we need two instances", "two instances"),
        ("What is the capital of France? I need it for the quiz tomorrow, sorry, for the exam.", "The answer is Paris."),
        ("What is the capital of France? I need it for the quiz tomorrow, sorry, for the exam.", "Paris."),
        ("Can you check the deployment? Also the build is red, I mean the CI build.", "The CI build."),
        ("Let's meet at 2, and please say no to the vendor about the new contract.", "To the vendor."),
        ("Купи молоко и хлеб по дороге домой. Позвони маме вечером, извини, завтра вечером.", "Завтра вечером."),
        ("Нам нужно обсудить бюджет на следующий квартал и решить кого нанимать", "Кого нанимать."),
        ("Je pense qu'on devrait annuler la réunion de demain parce que personne n'est prêt", "Personne n'est prêt."),
        ("Je ne sais pas si on peut dire non à ce client important qui paye bien", "À ce client important."),
        ("Envoie le rapport complet à toute l'équipe de direction avant la réunion de demain matin, pardon, à Claire.", "Envoie un message à Marc."),
    ]
    for (raw, output) in rejected {
        #expect(CleanupOutput.isSeverelyTruncated(output, original: raw), "\(raw) → \(output)")
        #expect(CleanupOutput.rejectionReason(output, original: raw)?.contains("dropping too much text") == true)
    }
}

@Test func truncationGuardIgnoresFillersAndAllowsDroppedRepetition() {
    #expect(!CleanupOutput.isSeverelyTruncated("I think we should go.", original: "um so uh um I uh um think uh we um should go"))
    #expect(!CleanupOutput.isSeverelyTruncated("Ну, давай завтра.", original: "ну э ну давай эээ ну эм завтра"))
    #expect(!CleanupOutput.isSeverelyTruncated("We need two instances.",
                                               original: "we need we need we need we need two two instances instances"))
}

@Test func mustKeepPhrasesAreNotTreatedAsCorrections() {
    for (raw, kept) in [
        ("Sorry, I missed your call, I'll ring you back tonight.", "Sorry, I missed your call. I'll ring you back tonight."),
        ("This is very, very important for the launch.", "This is very, very important for the launch."),
        ("C'est très, très important pour demain.", "C'est très, très important pour demain."),
        ("Нет, я не смогу прийти завтра.", "Нет, я не смогу прийти завтра."),
    ] {
        #expect(CleanupOutput.rejectionReason(kept, original: raw) == nil)
    }
    #expect(CleanupOutput.isSeverelyTruncated("I missed your call.",
        original: "Sorry I missed your call earlier today about the quarterly planning meeting, I missed your call."))
}

@Test func repairCuesNeedAPauseUnlessTheyArePhrases() {
    func cues(_ text: String) -> [String] {
        let words = SelfCorrection.words(text)
        return SelfCorrection.cueSpans(words).map { words[$0].map(\.key).joined(separator: " ") }
    }
    #expect(cues("Let's meet at 2 pm, sorry, at 6 pm") == ["sorry"])
    #expect(cues("Please say no to the vendor") == [])
    #expect(cues("Send it to John no wait to Mark") == ["no wait"])
    #expect(cues("Envoie-le à Marc, enfin non, à Claire") == ["enfin non"])
    #expect(cues("Позвони Ане, то есть Маше") == ["то есть"])
    #expect(cues("в два, э, нет, в шесть") == ["нет"])
}
