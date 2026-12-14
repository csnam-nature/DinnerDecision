# 출시 빌드(R8 축소)에서 지워지면 안 되는 것. Flutter Gradle 플러그인이 이 파일을 자동으로 넣는다.

# 광고 SDK(play-services-ads)가 쓰는 WorkManager는 앱 시작 때 Room DB(WorkDatabase_Impl)를
# 리플렉션으로 만든다. AGP 9의 R8에서 이 클래스의 기본 생성자가 지워져
# "Failed to create an instance of androidx.work.impl.WorkDatabase"로 Play 빌드가 켜지자마자 죽었다 (1.0.0 (4)).
-keep class * extends androidx.room.RoomDatabase { <init>(); }
-keep class androidx.work.impl.WorkDatabase_Impl { *; }
