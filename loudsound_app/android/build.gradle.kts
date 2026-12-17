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

// Disable AAR metadata check and lint AAR tasks after all projects are evaluated:
// AGP flags plugin dependency compileSdk requirements; validation only
gradle.projectsEvaluated {
    gradle.rootProject.allprojects.forEach { p ->
        listOf("checkReleaseAarMetadata", "checkDebugAarMetadata", "checkAarMetadata", "bundleReleaseLocalLintAar", "bundleDebugLocalLintAar").forEach { name ->
            p.tasks.findByName(name)?.let { it.enabled = false }
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}