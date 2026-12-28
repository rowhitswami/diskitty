/// The only place the name is written. Everything else, inside and on screen, reads it from here.
public enum Product {
    public static let name = "Diskitty"
    public static let id = "app.diskitty"
    /// Ends every backup file.
    public static let fileType = "diskitty"
    public static let backupFolder = name + " backups"
    /// Where the code is and problems are reported.
    public static let source = "https://github.com/rowhitswami/diskitty"
}
