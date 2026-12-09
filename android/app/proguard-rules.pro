# Release builds are shrunk by R8. Room (used by WorkManager, which the ads
# SDK pulls in) finds each database's generated <Name>_Impl class by name at
# runtime; without these rules R8 drops or renames it and the app crashes on
# launch ("Failed to create an instance of androidx.work.impl.WorkDatabase").
-keep class * extends androidx.room.RoomDatabase { <init>(); }
-keep class **.*_Impl { <init>(); }
-keep class androidx.work.impl.WorkDatabase_Impl { *; }
-keep class androidx.work.** { *; }
-dontwarn androidx.work.**
