import Testing
import Foundation
import UserNotifications
@testable import ExerciseTimer

// Plan-day reminder scheduling and the history merge that iCloud sync relies on.
// Everything runs on a fixed UTC clock, so dates and times are exact.

private let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}()

/// Monday 5 January 2026, 00:00 UTC, plus `days` and `hours`.
private func day(_ days: Int, hour: Int = 0) -> Date {
    let monday = utc.date(from: DateComponents(year: 2026, month: 1, day: 5))!
    return monday.addingTimeInterval(TimeInterval(days * 86_400 + hour * 3_600))
}

private func logged(_ plan: TrainingPlan, index: Int, at date: Date) -> CompletedWorkout {
    CompletedWorkout(date: date, kind: .workout, routineName: nil, duration: 1_800, completedNaturally: true,
                     records: [SetRecord(exerciseID: UUID(), exerciseIndex: 0, exerciseName: "Goblet Squat", round: 1, reps: 10,
                                         weight: 30, weightUnit: .lbs, activeDuration: 30, skipped: false, completedAt: date)],
                     planSession: PlanSessionRef(planID: plan.id, index: index))
}

@MainActor
struct PlanReminderTests {
    /// Mon / Wed / Fri, Full Body A and B alternating, starting Monday 5 January.
    let plan = PlanGenerator.make(.init(weekdays: [2, 4, 6], startDate: day(0)))

    @Test func remindsOnEveryPlanDayAtTheChosenTime() {
        let reminders = PlanReminders.upcoming(plan: plan, history: [], minutesAfterMidnight: 8 * 60,
                                               now: day(0, hour: 6), calendar: utc)
        #expect(reminders.count == 12)
        #expect(reminders[0].fireDate == day(0, hour: 8))
        #expect(reminders[1].fireDate == day(2, hour: 8))
        #expect(reminders[0].title == "Plan day: Full Body A")
        #expect(reminders[1].title == "Plan day: Full Body B")
        #expect(reminders[0].identifier.hasPrefix(PlanReminders.identifierPrefix))
    }

    @Test func skipsTodayOnceTheTimeHasPassed() {
        let reminders = PlanReminders.upcoming(plan: plan, history: [], minutesAfterMidnight: 8 * 60,
                                               now: day(0, hour: 9), calendar: utc)
        #expect(reminders.first?.fireDate == day(2, hour: 8))
    }

    @Test func skipsDaysAlreadyDone() {
        let history = [logged(plan, index: 0, at: day(0, hour: 18)), logged(plan, index: 1, at: day(2, hour: 18))]
        let reminders = PlanReminders.upcoming(plan: plan, history: history, minutesAfterMidnight: 8 * 60,
                                               now: day(3), calendar: utc)
        #expect(reminders.count == 10)
        #expect(reminders[0].fireDate == day(4, hour: 8))
        #expect(reminders[0].title == "Plan day: Full Body A")
    }

    @Test func behindScheduleNamesTheSessionThatIsUpNext() {
        // Monday was missed: Wednesday's reminder asks for Monday's workout, like "Up Next" does.
        let reminders = PlanReminders.upcoming(plan: plan, history: [], minutesAfterMidnight: 8 * 60,
                                               now: day(2, hour: 6), calendar: utc)
        #expect(reminders.count == 11)
        #expect(reminders[0].fireDate == day(2, hour: 8))
        #expect(reminders[0].title == "Plan day: Full Body A")
        #expect(reminders[0].body.hasPrefix("Week 1 of 4"))
    }

    @Test func noReminderTodayAfterTrainingToday() {
        // Caught up on Monday's workout early Wednesday: no nudge later that day.
        let history = [logged(plan, index: 0, at: day(2, hour: 5))]
        let reminders = PlanReminders.upcoming(plan: plan, history: history, minutesAfterMidnight: 8 * 60,
                                               now: day(2, hour: 6), calendar: utc)
        #expect(reminders.first?.fireDate == day(4, hour: 8))
        #expect(reminders.first?.title == "Plan day: Full Body B")
    }

    @Test func nothingAfterThePlanIsComplete() {
        let history = (0..<plan.totalSessions).map { logged(plan, index: $0, at: day(0, hour: 18)) }
        #expect(PlanReminders.upcoming(plan: plan, history: history, minutesAfterMidnight: 8 * 60,
                                       now: day(0, hour: 6), calendar: utc).isEmpty)
    }
}

@MainActor
struct HistoryMergeTests {
    private func store() -> WorkoutHistoryStore {
        WorkoutHistoryStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    @Test func mergeAddsOnlyNewWorkoutsInDateOrderAndPersists() {
        let plan = PlanGenerator.make(.init(startDate: day(0)))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let local = WorkoutHistoryStore(directory: dir)
        let wednesday = logged(plan, index: 1, at: day(2, hour: 18))
        local.add(wednesday)
        let monday = logged(plan, index: 0, at: day(0, hour: 18))

        #expect(local.merge([monday, wednesday]))
        #expect(local.workouts.map(\.id) == [monday.id, wednesday.id])
        #expect(!local.merge([monday]))
        #expect(WorkoutHistoryStore(directory: dir).workouts.map(\.id) == [monday.id, wednesday.id])
    }

    @Test func removeAndHooks() {
        let plan = PlanGenerator.make(.init(startDate: day(0)))
        let local = store()
        var added: [UUID] = []
        var deleted: [UUID] = []
        local.didAdd = { added.append($0.id) }
        local.didDelete = { deleted.append(contentsOf: $0) }

        let a = logged(plan, index: 0, at: day(0, hour: 18))
        let b = logged(plan, index: 1, at: day(2, hour: 18))
        local.add(a)
        local.merge([b])                       // from another device: no didAdd
        #expect(added == [a.id])
        #expect(local.remove(ids: [b.id]))     // cleared elsewhere: no didDelete
        #expect(deleted.isEmpty)
        local.deleteAll()
        #expect(deleted == [a.id])
    }

    @Test func deletingOnePlanWorkoutReopensItsSession() {
        let plan = PlanGenerator.make(.init(startDate: day(0)))
        let local = store()
        var deleted: [UUID] = []
        local.didDelete = { deleted.append(contentsOf: $0) }
        let real = logged(plan, index: 0, at: day(0, hour: 18))
        let test = logged(plan, index: 1, at: day(2, hour: 18))
        local.add(real)
        local.add(test)

        local.delete(ids: [test.id])
        #expect(local.workouts.map(\.id) == [real.id])
        #expect(deleted == [test.id])                       // passed on to iCloud sync
        #expect(plan.completedIndices(in: local.workouts) == [0])
        local.delete(ids: [UUID()])                         // unknown id: nothing to report
        #expect(deleted == [test.id])
    }
}

@MainActor
struct PlanNameTests {
    @Test func longRotationsGetAShortDefaultName() {
        #expect(PlanGenerator.defaultName(for: ["Push"]) == "Push")
        #expect(PlanGenerator.defaultName(for: ["Upper", "Lower"]) == "Upper / Lower")
        #expect(PlanGenerator.defaultName(for: ["Day 1: Push", "Day 2: Pull", "Day 3: Legs"]) == "Day 1: Push + 2 more")
    }
}

struct NotificationPresentationTests {
    @Test func sessionAlertsStayQuietWhileTheAppIsOpen() {
        #expect(NotificationRouter.presentationOptions(forIdentifier: "\(SessionController.notificationPrefix)-0") == [])
    }

    @Test func planRemindersStillShowWhileTheAppIsOpen() {
        let options = NotificationRouter.presentationOptions(forIdentifier: "\(PlanReminders.identifierPrefix)abc.0")
        #expect(options == [.banner, .list, .sound])
    }
}
