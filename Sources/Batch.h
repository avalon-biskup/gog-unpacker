// Copyright (C) 2026 avalon-biskup
// SPDX-License-Identifier: GPL-3.0-or-later
#import <Foundation/Foundation.h>
// Installers among the given files and folders (searched recursively), games before their DLCs.
NSArray *InstallersInPaths(NSArray *paths);
// Where an installer unpacks in "same folder" mode: its folder, or the one above a "DLC" folder.
NSString *HomeFolder(NSString *installer);
