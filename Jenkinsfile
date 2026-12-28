pipeline {
    // run the jobs ont he jenkins instance itself
    agent any
    tools {
        maven "MAVEN3.9.9"
        jdk "JDK17"
    }
    
    environment {
        SNAP_REPO = 'vprofile-snapshot'
		NEXUS_USER = 'admin'
		NEXUS_PASS = 'admin'
		RELEASE_REPO = 'vprofile-release'
		CENTRAL_REPO = 'vpro-maven-central'
		NEXUSIP = '172.31.11.229'
		NEXUSPORT = '8081'
		NEXUS_GRP_REPO = 'vpro-maven-group'
        NEXUS_LOGIN = 'nexuslogin'
    }
    // 
    stages {
        // name of the stage is Build
        // note we can have multiple stages in a pipeline
        stage('Build'){
            // note we can have multiple steps in a stage
            steps {
                // open a shell and run the command 
                // run maven command with settings.xml file and skip unit tests
                // settings.xml clarifies that maven dependencies should be downloaded from the nexus repository
                sh 'mvn -s settings.xml -DskipTests install'
            }
        }
    }
}