# Applied to apps that use this plugin when they build with R8.
#
# Every geofence trigger is handed to WorkManager, which creates the classes below by reflection.
# The keep rules that ship with WorkManager 2.9 and Room 2.5 are not enough for R8 full mode (the
# default since AGP 8): a release build either crashes at startup ("Failed to create an instance
# of class androidx.work.impl.WorkDatabase") or never runs the background handler ("Could not
# create Input Merger androidx.work.OverwritingInputMerger").
-keep class * extends androidx.room.RoomDatabase { <init>(); }
-keep class * extends androidx.work.InputMerger { <init>(); }
-keep class * extends androidx.work.ListenableWorker {
    public <init>(android.content.Context, androidx.work.WorkerParameters);
}
