allprojects {
    repositories {
        google()
        mavenCentral()
        // JitPack only for tesseract4android (on-device OCR fallback), nothing else.
        exclusiveContent {
            forRepository { maven("https://jitpack.io") }
            filter { includeGroup("cz.adaptech.tesseract4android") }
        }
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
// Android API 37 ships as platform "android-37.0" (minor API levels). Plugins that declare
// `compileSdk 37` look for "android-37", which doesn't exist, so the
// build fails. Pin them to 37.0. Must be registered before evaluationDependsOn below.
subprojects {
    if (name != "app") {
        afterEvaluate {
            (extensions.findByName("android") as? com.android.build.api.dsl.CommonExtension)?.let { android ->
                if (android.compileSdk == 37 && android.compileSdkMinor == null) android.compileSdkMinor = 0
            }
        }
    }
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
