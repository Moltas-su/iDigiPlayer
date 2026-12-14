#!/usr/bin/env python3
import os

def generate_project():
    project_dir = "iDigiPlayer.xcodeproj"
    os.makedirs(project_dir, exist_ok=True)
    shared_data_dir = os.path.join(project_dir, "xcshareddata", "xcschemes")
    os.makedirs(shared_data_dir, exist_ok=True)

    pbxproj_content = """// !$*UTF8*$!
{
	archiveVersion = 1;
	classes = {
	};
	objectVersion = 56;
	objects = {

/* Begin PBXBuildFile section */
		1001 /* AudioCDTrack.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2001 /* AudioCDTrack.swift */; };
		1002 /* OpticalDriveManager.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2002 /* OpticalDriveManager.swift */; };
		1003 /* AudioCDDetector.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2003 /* AudioCDDetector.swift */; };
		1004 /* AudioPlaybackController.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2004 /* AudioPlaybackController.swift */; };
		1005 /* ContentView.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2005 /* ContentView.swift */; };
		1006 /* iDigiPlayerApp.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2006 /* iDigiPlayerApp.swift */; };
		1007 /* DiscRecording.framework in Frameworks */ = {isa = PBXBuildFile; fileRef = 2007 /* DiscRecording.framework */; };
		1008 /* AVFoundation.framework in Frameworks */ = {isa = PBXBuildFile; fileRef = 2008 /* AVFoundation.framework */; };
		1009 /* AppKit.framework in Frameworks */ = {isa = PBXBuildFile; fileRef = 2009 /* AppKit.framework */; };
		1010 /* CDTOCParser.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2012 /* CDTOCParser.swift */; };
		1011 /* CDPCMStreamDecoder.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2013 /* CDPCMStreamDecoder.swift */; };
		1012 /* OpticalEngineConfiguration.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2014 /* OpticalEngineConfiguration.swift */; };
		1013 /* CDRAMCacheManager.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2015 /* CDRAMCacheManager.swift */; };
		1014 /* SettingsView.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2016 /* SettingsView.swift */; };
		1015 /* OpticalHardwareControl.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2017 /* OpticalHardwareControl.swift */; };
		1016 /* IOKit.framework in Frameworks */ = {isa = PBXBuildFile; fileRef = 2018 /* IOKit.framework */; };
		1017 /* SkeuomorphicStyles.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2019 /* SkeuomorphicStyles.swift */; };
		1018 /* BeoCDWellView.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2020 /* BeoCDWellView.swift */; };
		1019 /* RetroLCDDisplayView.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2021 /* RetroLCDDisplayView.swift */; };
		1020 /* BeoControlDeckView.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2022 /* BeoControlDeckView.swift */; };
		1022 /* HiFiExpansionWings.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2024 /* HiFiExpansionWings.swift */; };
		1023 /* WaveformPeakAnalyzer.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2025 /* WaveformPeakAnalyzer.swift */; };
		1024 /* KeyboardControlHandler.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2026 /* KeyboardControlHandler.swift */; };
		1025 /* DigitalMediaModels.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2027 /* DigitalMediaModels.swift */; };
		1026 /* NavidromeClient.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2028 /* NavidromeClient.swift */; };
		1027 /* LocalMusicLibraryManager.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2029 /* LocalMusicLibraryManager.swift */; };
		1028 /* DigitalAudioPlayerEngine.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2030 /* DigitalAudioPlayerEngine.swift */; };
		1029 /* DigitalPlayerView.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2031 /* DigitalPlayerView.swift */; };
		1030 /* MetadataArchiveStore.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2032 /* MetadataArchiveStore.swift */; };
		1031 /* PlaylistManager.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2033 /* PlaylistManager.swift */; };
		1032 /* OfflineDownloadManager.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2034 /* OfflineDownloadManager.swift */; };
		1033 /* CoreAudioSampleRateController.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2035 /* CoreAudioSampleRateController.swift */; };
		1034 /* MusicVisualizerWindowView.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2036 /* MusicVisualizerWindowView.swift */; };
		1035 /* OpticalBackdropConfiguration.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2037 /* OpticalBackdropConfiguration.swift */; };
		1036 /* LibraryArtworkRainfall.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2038 /* LibraryArtworkRainfall.swift */; };
		1037 /* OpticalDeckBackdropView.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2039 /* OpticalDeckBackdropView.swift */; };
		1038 /* ChristmasThemeEffects.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2040 /* ChristmasThemeEffects.swift */; };
		1039 /* AppTutorialOverlay.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2041 /* AppTutorialOverlay.swift */; };
		1040 /* UpdateManager.swift in Sources */ = {isa = PBXBuildFile; fileRef = 2042 /* UpdateManager.swift */; };
		1044 /* DiskArbitration.framework in Frameworks */ = {isa = PBXBuildFile; fileRef = 2046 /* DiskArbitration.framework */; };
		1045 /* AudioToolbox.framework in Frameworks */ = {isa = PBXBuildFile; fileRef = 2047 /* AudioToolbox.framework */; };
		1046 /* AppIcon.icon in Resources */ = {isa = PBXBuildFile; fileRef = 2048 /* AppIcon.icon */; };
		1047 /* Sparkle in Frameworks */ = {isa = PBXBuildFile; productRef = 2049 /* Sparkle */; };
/* End PBXBuildFile section */

/* Begin PBXFileReference section */
		2000 /* iDigiPlayer.app */ = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = iDigiPlayer.app; sourceTree = BUILT_PRODUCTS_DIR; };
		2001 /* AudioCDTrack.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Model/AudioCDTrack.swift"; sourceTree = "<group>"; };
		2002 /* OpticalDriveManager.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Hardware/OpticalDriveManager.swift"; sourceTree = "<group>"; };
		2003 /* AudioCDDetector.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Hardware/AudioCDDetector.swift"; sourceTree = "<group>"; };
		2004 /* AudioPlaybackController.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Playback/AudioPlaybackController.swift"; sourceTree = "<group>"; };
		2005 /* ContentView.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Views/ContentView.swift"; sourceTree = "<group>"; };
		2006 /* iDigiPlayerApp.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/App/iDigiPlayerApp.swift"; sourceTree = "<group>"; };
		2007 /* DiscRecording.framework */ = {isa = PBXFileReference; lastKnownFileType = wrapper.framework; name = DiscRecording.framework; path = System/Library/Frameworks/DiscRecording.framework; sourceTree = SDKROOT; };
		2008 /* AVFoundation.framework */ = {isa = PBXFileReference; lastKnownFileType = wrapper.framework; name = AVFoundation.framework; path = System/Library/Frameworks/AVFoundation.framework; sourceTree = SDKROOT; };
		2009 /* AppKit.framework */ = {isa = PBXFileReference; lastKnownFileType = wrapper.framework; name = AppKit.framework; path = System/Library/Frameworks/AppKit.framework; sourceTree = SDKROOT; };
		2010 /* Info.plist */ = {isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = "Resources/Info.plist"; sourceTree = "<group>"; };
		2011 /* iDigiPlayer.entitlements */ = {isa = PBXFileReference; lastKnownFileType = text.plist.entitlements; path = "Resources/iDigiPlayer.entitlements"; sourceTree = "<group>"; };
		2012 /* CDTOCParser.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Model/CDTOCParser.swift"; sourceTree = "<group>"; };
		2013 /* CDPCMStreamDecoder.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Playback/CDPCMStreamDecoder.swift"; sourceTree = "<group>"; };
		2014 /* OpticalEngineConfiguration.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Model/OpticalEngineConfiguration.swift"; sourceTree = "<group>"; };
		2015 /* CDRAMCacheManager.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Playback/CDRAMCacheManager.swift"; sourceTree = "<group>"; };
		2016 /* SettingsView.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Views/SettingsView.swift"; sourceTree = "<group>"; };
		2017 /* OpticalHardwareControl.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Hardware/OpticalHardwareControl.swift"; sourceTree = "<group>"; };
		2018 /* IOKit.framework */ = {isa = PBXFileReference; lastKnownFileType = wrapper.framework; name = IOKit.framework; path = System/Library/Frameworks/IOKit.framework; sourceTree = SDKROOT; };
		2019 /* SkeuomorphicStyles.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Views/SkeuomorphicStyles.swift"; sourceTree = "<group>"; };
		2020 /* BeoCDWellView.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Views/BeoCDWellView.swift"; sourceTree = "<group>"; };
		2021 /* RetroLCDDisplayView.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Views/RetroLCDDisplayView.swift"; sourceTree = "<group>"; };
		2022 /* BeoControlDeckView.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Views/BeoControlDeckView.swift"; sourceTree = "<group>"; };
		2024 /* HiFiExpansionWings.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Views/HiFiExpansionWings.swift"; sourceTree = "<group>"; };
		2025 /* WaveformPeakAnalyzer.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Playback/WaveformPeakAnalyzer.swift"; sourceTree = "<group>"; };
		2026 /* KeyboardControlHandler.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Playback/KeyboardControlHandler.swift"; sourceTree = "<group>"; };
		2027 /* DigitalMediaModels.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/MediaLibrary/DigitalMediaModels.swift"; sourceTree = "<group>"; };
		2028 /* NavidromeClient.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/MediaLibrary/NavidromeClient.swift"; sourceTree = "<group>"; };
		2029 /* LocalMusicLibraryManager.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/MediaLibrary/LocalMusicLibraryManager.swift"; sourceTree = "<group>"; };
		2030 /* DigitalAudioPlayerEngine.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/MediaLibrary/DigitalAudioPlayerEngine.swift"; sourceTree = "<group>"; };
		2031 /* DigitalPlayerView.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Views/DigitalPlayerView.swift"; sourceTree = "<group>"; };
		2032 /* MetadataArchiveStore.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/MediaLibrary/MetadataArchiveStore.swift"; sourceTree = "<group>"; };
		2033 /* PlaylistManager.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/MediaLibrary/PlaylistManager.swift"; sourceTree = "<group>"; };
		2034 /* OfflineDownloadManager.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/MediaLibrary/OfflineDownloadManager.swift"; sourceTree = "<group>"; };
		2035 /* CoreAudioSampleRateController.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Playback/CoreAudioSampleRateController.swift"; sourceTree = "<group>"; };
		2036 /* MusicVisualizerWindowView.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Views/MusicVisualizerWindowView.swift"; sourceTree = "<group>"; };
		2037 /* OpticalBackdropConfiguration.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Model/OpticalBackdropConfiguration.swift"; sourceTree = "<group>"; };
		2038 /* LibraryArtworkRainfall.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Views/LibraryArtworkRainfall.swift"; sourceTree = "<group>"; };
		2039 /* OpticalDeckBackdropView.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Views/OpticalDeckBackdropView.swift"; sourceTree = "<group>"; };
		2040 /* ChristmasThemeEffects.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Views/ChristmasThemeEffects.swift"; sourceTree = "<group>"; };
		2041 /* AppTutorialOverlay.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/Views/AppTutorialOverlay.swift"; sourceTree = "<group>"; };
		2042 /* UpdateManager.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Sources/iDigiPlayer/App/UpdateManager.swift"; sourceTree = "<group>"; };
		2046 /* DiskArbitration.framework */ = {isa = PBXFileReference; lastKnownFileType = wrapper.framework; name = DiskArbitration.framework; path = System/Library/Frameworks/DiskArbitration.framework; sourceTree = SDKROOT; };
		2047 /* AudioToolbox.framework */ = {isa = PBXFileReference; lastKnownFileType = wrapper.framework; name = AudioToolbox.framework; path = System/Library/Frameworks/AudioToolbox.framework; sourceTree = SDKROOT; };
		2048 /* AppIcon.icon */ = {isa = PBXFileReference; lastKnownFileType = folder.iconcomposer.icon; path = "Resources/AppIcon.icon"; sourceTree = "<group>"; };
/* End PBXFileReference section */

/* Begin PBXFrameworksBuildPhase section */
		3001 /* Frameworks */ = {
			isa = PBXFrameworksBuildPhase;
			buildActionMask = 2147483647;
			files = (
				1007 /* DiscRecording.framework in Frameworks */,
				1008 /* AVFoundation.framework in Frameworks */,
				1009 /* AppKit.framework in Frameworks */,
				1016 /* IOKit.framework in Frameworks */,
				1044 /* DiskArbitration.framework in Frameworks */,
				1045 /* AudioToolbox.framework in Frameworks */,
				1047 /* Sparkle in Frameworks */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
		4000 /* MainGroup */ = {
			isa = PBXGroup;
			children = (
				4001 /* Sources */,
				4002 /* Resources */,
				4003 /* Frameworks */,
				4004 /* Products */,
			);
			sourceTree = "<group>";
		};
		4001 /* Sources */ = {
			isa = PBXGroup;
			children = (
				2006 /* iDigiPlayerApp.swift */,
				2042 /* UpdateManager.swift */,
				2005 /* ContentView.swift */,
				2036 /* MusicVisualizerWindowView.swift */,
				2038 /* LibraryArtworkRainfall.swift */,
				2039 /* OpticalDeckBackdropView.swift */,
				2040 /* ChristmasThemeEffects.swift */,
				2041 /* AppTutorialOverlay.swift */,
				2016 /* SettingsView.swift */,
				2019 /* SkeuomorphicStyles.swift */,
				2020 /* BeoCDWellView.swift */,
				2021 /* RetroLCDDisplayView.swift */,
				2022 /* BeoControlDeckView.swift */,
				2024 /* HiFiExpansionWings.swift */,
				2031 /* DigitalPlayerView.swift */,
				2027 /* DigitalMediaModels.swift */,
				2028 /* NavidromeClient.swift */,
				2029 /* LocalMusicLibraryManager.swift */,
				2030 /* DigitalAudioPlayerEngine.swift */,
				2032 /* MetadataArchiveStore.swift */,
				2033 /* PlaylistManager.swift */,
				2034 /* OfflineDownloadManager.swift */,
				2001 /* AudioCDTrack.swift */,
				2012 /* CDTOCParser.swift */,
				2014 /* OpticalEngineConfiguration.swift */,
				2037 /* OpticalBackdropConfiguration.swift */,
				2002 /* OpticalDriveManager.swift */,
				2003 /* AudioCDDetector.swift */,
				2017 /* OpticalHardwareControl.swift */,
				2013 /* CDPCMStreamDecoder.swift */,
				2015 /* CDRAMCacheManager.swift */,
				2004 /* AudioPlaybackController.swift */,
				2025 /* WaveformPeakAnalyzer.swift */,
				2026 /* KeyboardControlHandler.swift */,
				2035 /* CoreAudioSampleRateController.swift */,
			);
			name = Sources;
			sourceTree = "<group>";
		};
		4002 /* Resources */ = {
			isa = PBXGroup;
			children = (
				2010 /* Info.plist */,
				2011 /* iDigiPlayer.entitlements */,
				2048 /* AppIcon.icon */,
			);
			name = Resources;
			sourceTree = "<group>";
		};
		4003 /* Frameworks */ = {
			isa = PBXGroup;
			children = (
				2007 /* DiscRecording.framework */,
				2008 /* AVFoundation.framework */,
				2009 /* AppKit.framework */,
				2018 /* IOKit.framework */,
				2046 /* DiskArbitration.framework */,
				2047 /* AudioToolbox.framework */,
			);
			name = Frameworks;
			sourceTree = "<group>";
		};
		4004 /* Products */ = {
			isa = PBXGroup;
			children = (
				2000 /* iDigiPlayer.app */,
			);
			name = Products;
			sourceTree = "<group>";
		};
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
		5001 /* iDigiPlayer */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = 7002 /* Build configuration list for PBXNativeTarget "iDigiPlayer" */;
			buildPhases = (
				6001 /* Sources */,
				3001 /* Frameworks */,
				6002 /* Resources */,
				6003 /* Compile Bundled Optical Helper */,
			);
			buildRules = (
			);
			dependencies = (
			);
			name = iDigiPlayer;
			packageProductDependencies = (
				2049 /* Sparkle */,
			);
			productName = iDigiPlayer;
			productReference = 2000 /* iDigiPlayer.app */;
			productType = "com.apple.product-type.application";
		};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
		0001 /* Project object */ = {
			isa = PBXProject;
			attributes = {
				BuildIndependentTargetsInParallel = 1;
				LastSwiftUpdateCheck = 1600;
				LastUpgradeCheck = 1600;
				TargetAttributes = {
					5001 = {
						CreatedOnToolsVersion = 16.0;
					};
				};
			};
			buildConfigurationList = 7001 /* Build configuration list for PBXProject "iDigiPlayer" */;
			compatibilityVersion = "Xcode 14.0";
			developmentRegion = en;
			hasScannedForEncodings = 0;
			knownRegions = (
				en,
				Base,
			);
			mainGroup = 4000 /* MainGroup */;
			packageReferences = (
				9001 /* XCRemoteSwiftPackageReference "Sparkle" */,
			);
			productRefGroup = 4004 /* Products */;
			projectDirPath = "";
			projectRoot = "";
			targets = (
				5001 /* iDigiPlayer */,
			);
		};
/* End PBXProject section */

/* Begin PBXResourcesBuildPhase section */
		6002 /* Resources */ = {
			isa = PBXResourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				1046 /* AppIcon.icon in Resources */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXResourcesBuildPhase section */

/* Begin PBXShellScriptBuildPhase section */
		6003 /* Compile Bundled Optical Helper */ = {
			isa = PBXShellScriptBuildPhase;
			buildActionMask = 2147483647;
			files = (
			);
			inputPaths = (
				"$(SRCROOT)/Sources/iDigiPlayer/Hardware/OpticalHardwareControl.swift",
			);
			name = "Compile Bundled Optical Helper";
			outputPaths = (
				"$(TARGET_BUILD_DIR)/$(CONTENTS_FOLDER_PATH)/Helpers/iDigiOpticalHelper",
			);
			runOnlyForDeploymentPostprocessing = 0;
			shellPath = /bin/zsh;
			shellScript = "/usr/bin/python3 \\"${SRCROOT}/scripts/build_optical_helper.py\\"\\n";
		};
/* End PBXShellScriptBuildPhase section */

/* Begin PBXSourcesBuildPhase section */
		6001 /* Sources */ = {
			isa = PBXSourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				1001 /* AudioCDTrack.swift in Sources */,
				1010 /* CDTOCParser.swift in Sources */,
				1012 /* OpticalEngineConfiguration.swift in Sources */,
				1035 /* OpticalBackdropConfiguration.swift in Sources */,
				1002 /* OpticalDriveManager.swift in Sources */,
				1003 /* AudioCDDetector.swift in Sources */,
				1015 /* OpticalHardwareControl.swift in Sources */,
				1011 /* CDPCMStreamDecoder.swift in Sources */,
				1013 /* CDRAMCacheManager.swift in Sources */,
				1004 /* AudioPlaybackController.swift in Sources */,
				1023 /* WaveformPeakAnalyzer.swift in Sources */,
				1024 /* KeyboardControlHandler.swift in Sources */,
				1033 /* CoreAudioSampleRateController.swift in Sources */,
				1005 /* ContentView.swift in Sources */,
				1034 /* MusicVisualizerWindowView.swift in Sources */,
				1036 /* LibraryArtworkRainfall.swift in Sources */,
				1037 /* OpticalDeckBackdropView.swift in Sources */,
				1038 /* ChristmasThemeEffects.swift in Sources */,
				1039 /* AppTutorialOverlay.swift in Sources */,
				1014 /* SettingsView.swift in Sources */,
				1017 /* SkeuomorphicStyles.swift in Sources */,
				1018 /* BeoCDWellView.swift in Sources */,
				1019 /* RetroLCDDisplayView.swift in Sources */,
				1020 /* BeoControlDeckView.swift in Sources */,
				1022 /* HiFiExpansionWings.swift in Sources */,
				1029 /* DigitalPlayerView.swift in Sources */,
				1025 /* DigitalMediaModels.swift in Sources */,
				1026 /* NavidromeClient.swift in Sources */,
				1027 /* LocalMusicLibraryManager.swift in Sources */,
				1028 /* DigitalAudioPlayerEngine.swift in Sources */,
				1030 /* MetadataArchiveStore.swift in Sources */,
				1031 /* PlaylistManager.swift in Sources */,
				1032 /* OfflineDownloadManager.swift in Sources */,
				1006 /* iDigiPlayerApp.swift in Sources */,
				1040 /* UpdateManager.swift in Sources */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXSourcesBuildPhase section */

/* Begin XCBuildConfiguration section */
		8001 /* Debug */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				ALWAYS_SEARCH_USER_PATHS = NO;
				CLANG_ANALYZER_NONNULL = YES;
				CLANG_CXX_LANGUAGE_STANDARD = "gnu++20";
				CLANG_ENABLE_MODULES = YES;
				CLANG_ENABLE_OBJC_ARC = YES;
				COPY_PHASE_STRIP = NO;
				DEBUG_INFORMATION_FORMAT = dwarf;
				ENABLE_STRICT_OBJC_MSGSEND = YES;
				ENABLE_TESTABILITY = YES;
				GCC_DYNAMIC_NO_PIC = NO;
				GCC_NO_COMMON_BLOCKS = YES;
				GCC_OPTIMIZATION_LEVEL = 0;
				GCC_PREPROCESSOR_DEFINITIONS = (
					"DEBUG=1",
					"$(inherited)",
				);
				GCC_WARN_64_TO_32_BIT_CONVERSION = YES;
				GCC_WARN_ABOUT_RETURN_TYPE = YES_ERROR;
				GCC_WARN_UNDECLARED_SELECTOR = YES;
				GCC_WARN_UNINITIALIZED_AUTOS = YES_AGGRESSIVE;
				GCC_WARN_UNUSED_FUNCTION = YES;
				GCC_WARN_UNUSED_VARIABLE = YES;
				MACOSX_DEPLOYMENT_TARGET = 14.0;
				MTL_ENABLE_DEBUG_INFO = INCLUDE_SOURCE;
				MTL_FAST_MATH = YES;
				ONLY_ACTIVE_ARCH = YES;
				SDKROOT = macosx;
				SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG;
				SWIFT_OPTIMIZATION_LEVEL = "-Onone";
			};
			name = Debug;
		};
		8002 /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				ALWAYS_SEARCH_USER_PATHS = NO;
				CLANG_ANALYZER_NONNULL = YES;
				CLANG_CXX_LANGUAGE_STANDARD = "gnu++20";
				CLANG_ENABLE_MODULES = YES;
				CLANG_ENABLE_OBJC_ARC = YES;
				COPY_PHASE_STRIP = NO;
				DEBUG_INFORMATION_FORMAT = "dwarf-with-dsym";
				ENABLE_NS_ASSERTIONS = NO;
				ENABLE_STRICT_OBJC_MSGSEND = YES;
				GCC_NO_COMMON_BLOCKS = YES;
				GCC_WARN_64_TO_32_BIT_CONVERSION = YES;
				GCC_WARN_ABOUT_RETURN_TYPE = YES_ERROR;
				GCC_WARN_UNDECLARED_SELECTOR = YES;
				GCC_WARN_UNINITIALIZED_AUTOS = YES_AGGRESSIVE;
				GCC_WARN_UNUSED_FUNCTION = YES;
				GCC_WARN_UNUSED_VARIABLE = YES;
				MACOSX_DEPLOYMENT_TARGET = 14.0;
				MTL_ENABLE_DEBUG_INFO = NO;
				MTL_FAST_MATH = YES;
				SDKROOT = macosx;
				SWIFT_COMPILATION_MODE = "wholemodule";
				SWIFT_OPTIMIZATION_LEVEL = "-O";
			};
			name = Release;
		};
		8003 /* Debug */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				APP_SHORTCUTS_ENABLE_FLEXIBLE_MATCHING = NO;
				ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_ENTITLEMENTS = "Resources/iDigiPlayer.entitlements";
				CODE_SIGN_IDENTITY = "-";
				CODE_SIGN_STYLE = Manual;
				COMBINE_HIDPI_IMAGES = YES;
				ENABLE_APP_INTENTS = NO;
				LM_SKIP_METADATA_EXTRACTION = YES;
				ENABLE_HARDENED_RUNTIME = NO;
				GENERATE_INFOPLIST_FILE = NO;
				INFOPLIST_FILE = "Resources/Info.plist";
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/../Frameworks",
				);
				PRODUCT_BUNDLE_IDENTIFIER = "com.iDigiPlayer.app";
				PRODUCT_NAME = "$(TARGET_NAME)";
				SWIFT_EMIT_LOC_STRINGS = NO;
				SWIFT_VERSION = 5.0;
			};
			name = Debug;
		};
		8004 /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				APP_SHORTCUTS_ENABLE_FLEXIBLE_MATCHING = NO;
				ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_ENTITLEMENTS = "Resources/iDigiPlayer.entitlements";
				CODE_SIGN_IDENTITY = "-";
				CODE_SIGN_STYLE = Manual;
				COMBINE_HIDPI_IMAGES = YES;
				ENABLE_APP_INTENTS = NO;
				LM_SKIP_METADATA_EXTRACTION = YES;
				ENABLE_HARDENED_RUNTIME = NO;
				GENERATE_INFOPLIST_FILE = NO;
				INFOPLIST_FILE = "Resources/Info.plist";
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/../Frameworks",
				);
				PRODUCT_BUNDLE_IDENTIFIER = "com.iDigiPlayer.app";
				PRODUCT_NAME = "$(TARGET_NAME)";
				SWIFT_EMIT_LOC_STRINGS = NO;
				SWIFT_VERSION = 5.0;
			};
			name = Release;
		};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
		7001 /* Build configuration list for PBXProject "iDigiPlayer" */ = {
			isa = XCConfigurationList;
			buildConfigurations = (
				8001 /* Debug */,
				8002 /* Release */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Release;
		};
		7002 /* Build configuration list for PBXNativeTarget "iDigiPlayer" */ = {
			isa = XCConfigurationList;
			buildConfigurations = (
				8003 /* Debug */,
				8004 /* Release */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Release;
		};
/* End XCConfigurationList section */

/* Begin XCRemoteSwiftPackageReference section */
		9001 /* XCRemoteSwiftPackageReference "Sparkle" */ = {
			isa = XCRemoteSwiftPackageReference;
			repositoryURL = "https://github.com/sparkle-project/Sparkle";
			requirement = {
				kind = upToNextMajorVersion;
				minimumVersion = 2.11.0;
			};
		};
/* End XCRemoteSwiftPackageReference section */

/* Begin XCSwiftPackageProductDependency section */
		2049 /* Sparkle */ = {
			isa = XCSwiftPackageProductDependency;
			package = 9001 /* XCRemoteSwiftPackageReference "Sparkle" */;
			productName = Sparkle;
		};
/* End XCSwiftPackageProductDependency section */
	};
	rootObject = 0001 /* Project object */;
}
"""
    with open(os.path.join(project_dir, "project.pbxproj"), "w") as f:
        f.write(pbxproj_content)

    scheme_content = """<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1600"
   version = "1.7">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "5001"
               BuildableName = "iDigiPlayer.app"
               BlueprintName = "iDigiPlayer"
               ReferencedContainer = "container:iDigiPlayer.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
      </Testables>
   </TestAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "5001"
            BuildableName = "iDigiPlayer.app"
            BlueprintName = "iDigiPlayer"
            ReferencedContainer = "container:iDigiPlayer.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction
      buildConfiguration = "Release"
      shouldUseLaunchSchemeArgsEnv = "YES"
      savedToolIdentifier = ""
      useCustomWorkingDirectory = "NO"
      debugDocumentVersioning = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "5001"
            BuildableName = "iDigiPlayer.app"
            BlueprintName = "iDigiPlayer"
            ReferencedContainer = "container:iDigiPlayer.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction
      buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
"""
    with open(os.path.join(shared_data_dir, "iDigiPlayer.xcscheme"), "w") as f:
        f.write(scheme_content)
    print("Successfully generated iDigiPlayer.xcodeproj")

if __name__ == "__main__":
    generate_project()
