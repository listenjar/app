// The plans left for Google's or Apple's page, in a browser, where the app is
// the page: nothing of it on the installed apps, which wait for the sign-in
// with the sheet still open (plans.dart).

/// What the plans were on as the page left to sign in: the picked [price], by
/// its lookup key, and how they opened.
typedef PlansReturn = ({String price, String title, bool cloud, String from});

void leavePlans(PlansReturn? left) {}

PlansReturn? takePlansReturn() => null;
