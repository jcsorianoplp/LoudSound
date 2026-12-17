allprojects {
    repositories {
        google()
        mavenCentral()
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
subprojects {
    project.evaluationDependsOn(":app")
}

// flutter_webrtc 0.12.x hardcodes compileSdkVersion 31 while Flutter 3.50.2 pulls in
// AndroidX dependencies requiring compileSdk >= 34. Raise compileSdk via AGP's finalizeDsl
// instead of disabling check*AarMetadata (which breaks bundle*LocalLintAar input checks
// and in turn breaks release lint's ExtractAarTransform).
subprojects {
    pluginManager.withPlugin("com.android.library") {
        extensions
            .getByType(com.android.build.api.variant.LibraryAndroidComponentsExtension::class.java)
            .finalizeDsl { ext ->
                if ((ext.compileSdk ?: 0) < 34) {
                    ext.compileSdk = 34
                }
            }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}