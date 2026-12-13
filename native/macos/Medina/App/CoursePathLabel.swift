import Foundation
import MedinaCore

/// Turns raw server paths such as
/// `[ Site.com ] Udemy - Course / ~Get Your Files Here ! / Section`
/// into human labels: a clean course title and the innermost meaningful section.
struct CoursePathLabel: Equatable {
    let course: String
    let section: String?

    init(_ rawPath: String) {
        let parts = rawPath.components(separatedBy: " / ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let course = CourseName.clean(parts.first ?? rawPath)
        let meaningful = parts.dropFirst().filter { !Self.isNoise($0, course: course) }
        self.course = course
        self.section = meaningful.last.map(CourseName.clean)
    }

    /// "Course · Section", or just the course when no section survives.
    var joined: String {
        guard let section, !section.isEmpty, section != course else { return course }
        return "\(course) · \(section)"
    }

    private static func isNoise(_ component: String, course: String) -> Bool {
        let letters = component.lowercased().filter { $0.isLetter || $0.isNumber }
        if letters.isEmpty || letters.contains("getyourfileshere") { return true }
        return CourseName.isWrapperDirectoryName(component, forCourse: course)
    }
}
