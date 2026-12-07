import Foundation
import Testing
@testable import NamiCore

@Test func theFirstTranslationAsksForANaturalFamilyMessageInTheTargetLanguage() {
    let session = TranslationSession(original: "мам привет мы завтра приедем", source: "ru", target: "fr")
    let sent = session.messages(for: .first)
    #expect(sent.count == 2)
    #expect(sent[0].role == "system")
    #expect(sent[0].content.contains("into French, to send in a chat with their family"))
    #expect(sent[0].content.contains("\"tu\""))
    #expect(sent[0].content.contains("tu me manques"))
    #expect(sent[0].content.contains("Reply with the translation only"))
    #expect(sent[1] == ModelPromptMessage(role: "user", content: "Dictated message (Russian):\nмам привет мы завтра приедем"))
    let german = TranslationPrompt.system(target: "de")
    #expect(german.contains("into German") && german.contains("\"du\"") && !german.contains("manques"))
    let unknownSource = TranslationSession(original: "hi", source: "auto", target: "en").messages(for: .first)
    #expect(unknownSource[1].content == "Dictated message:\nhi")
}

@Test func aRewriteStartsFromTheVersionOnScreenAndKeepsTheOriginal() {
    var session = TranslationSession(original: "I miss you guys", source: "en", target: "fr")
    session.add("Vous me manquez.", for: .first)
    let casual = session.messages(for: .tone(.casual))
    #expect(casual.count == 4)
    #expect(casual[1].content == "Dictated message (English):\nI miss you guys")
    #expect(casual[2] == ModelPromptMessage(role: "assistant", content: "Vous me manquez."))
    #expect(casual[3].content.hasPrefix("Rewrite your last translation: make it more casual"))
    #expect(casual[3].content.contains("native French speaker"))

    let spoken = session.messages(for: .spoken("more casual, use tu"))
    #expect(spoken[3].content.contains("the user said: \"more casual, use tu\""))
    #expect(spoken[3].content.contains("never part of the message"))
    #expect(session.messages(for: .again)[3].content.contains("another way, with the same meaning"))
    #expect(TranslationRequest.first.temperature < TranslationRequest.again.temperature)
    #expect(TranslationRequest.spoken("use tu").kind == "spoken")
}

@Test func versionsStackUpAndEarlierOnesStayAKeyAway() {
    var session = TranslationSession(original: "hello", source: "en", target: "fr")
    #expect(session.current == nil && session.position == nil)
    session.add("Salut", for: .first)
    #expect(session.position == nil)
    session.add("Coucou", for: .tone(.casual))
    session.add("Bonjour à tous", for: .tone(.serious))
    #expect(session.position == "3/3" && session.current?.text == "Bonjour à tous")
    #expect(session.current?.request.tone == .serious)
    session.goBack()
    session.goBack()
    session.goBack()
    #expect(session.position == "1/3" && !session.canGoBack && session.canGoForward)
    session.add("Salut !", for: .again)
    #expect(session.position == "4/4" && session.current?.text == "Salut !")
    #expect(session.messages(for: .again)[2].content == "Salut !")
    session.retarget("de")
    #expect(session.target == "de" && session.versions.isEmpty && session.original == "hello")
}

@Test func thePanelKeepsOneMessageAndDropsAnswersItNoLongerWaitsFor() throws {
    var state = TranslationState()
    #expect(state.text == nil && !state.isTranslating)
    let first = state.begin(original: "мам привет", source: "ru", target: "fr")
    #expect(first.request == .first && first.session.original == "мам привет")
    #expect(state.isTranslating && state.showingOriginal && state.text == "мам привет")
    #expect(state.ask(.tone(.casual)) == nil)
    var accepted = state.receive("Coucou maman", for: first)
    #expect(accepted && !state.isTranslating && state.text == "Coucou maman")

    let warmerTicket = state.ask(.tone(.warmer))
    let warmer = try #require(warmerTicket)
    #expect(warmer.session.current?.text == "Coucou maman")
    let againTicket = state.ask(.again)
    let again = try #require(againTicket)
    accepted = state.receive("Coucou ma petite maman", for: warmer)
    #expect(!accepted)
    accepted = state.receive("Salut maman", for: again)
    #expect(accepted && state.session?.position == "2/2" && state.text == "Salut maman")
    state.goBack()
    #expect(state.text == "Coucou maman")
    state.showsOriginal = true
    #expect(state.text == "мам привет")

    let shorterTicket = state.ask(.tone(.shorter))
    let shorter = try #require(shorterTicket)
    state.fail("No answer from Groq.", for: shorter)
    #expect(state.failure != nil && state.text == "Coucou maman")
    let retriedTicket = state.retry()
    let retried = try #require(retriedTicket)
    #expect(retried.request == .tone(.shorter) && state.failure == nil)

    state.stop()
    accepted = state.receive("Coucou", for: retried)
    #expect(!state.isTranslating && !accepted && state.session?.versions.count == 2)
    let germanTicket = state.retarget("de")
    let german = try #require(germanTicket)
    #expect(german.request == .first && state.session?.versions.isEmpty == true && state.text == "мам привет")
    state.stop()
    #expect(state.session == nil && state.text == nil)
}

@Test func translationTargetsMatchNamiForIOS() {
    #expect(TranslationLanguages.targets == ["fr", "en", "ru", "de", "es", "it"])
    #expect(TranslationLanguages.defaultTarget == "fr" && TranslationLanguages.code("fr") == "FR")
    #expect(TranslationTone.allCases.map(\.title) == ["Casual", "Serious", "Warmer", "Joking", "Shorter"])
    #expect(LanguageNames.english("ru") == "Russian" && LanguageNames.english("auto") == nil)
}
