#import <Foundation/Foundation.h>

// Only the settings helper handles secrets. The SSH session passes a reference.
BOOL XStoreSSHPassword(NSDictionary *profile, NSString *password);
BOOL XDeleteSSHPassword(NSDictionary *profile);
int XSSHAskPass(NSString *prompt);
