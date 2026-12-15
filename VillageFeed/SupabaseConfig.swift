import Foundation

// Anon key is publishable; fill these in after the Supabase project exists (see DISPATCH.md).
// Leaving them empty runs the app in demo mode (no auth, seeded data).
enum SupabaseConfig {
    static let url = "https://swjnmgfyvagkyugsndiv.supabase.co"
    static let anonKey = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InN3am5tZ2Z5dmFna3l1Z3NuZGl2Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODMzMDkwOTUsImV4cCI6MjA5ODg4NTA5NX0.eIZgiLK2Wc8vIxnSen9yhcL5JSkcRRptyF8AuBDRU9Q"

    static var isConfigured: Bool { !url.isEmpty && !anonKey.isEmpty }
    static let redirectURL = URL(string: "villagefeed://auth-callback")!
    static let redirectScheme = "villagefeed"
}
