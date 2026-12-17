# Android-only build quick guide

You can build Touropia without a computer using GitHub's website and Actions:

1. Create a new empty repository named `touropia` in your GitHub account.
2. Extract `Touropia_Flutter_Source.zip` on your phone.
3. Upload the files and folders inside the `touropia` project folder to the repository root. Keep the `.github` folder and its `workflows` subfolder.
4. In GitHub, open the repository's **Actions** tab.
5. Select **Build Touropia APK**, tap **Run workflow**, and run it on `main`.
6. When it succeeds, open the workflow run and download the `Touropia-Android-APK` artifact.
7. Extract the artifact ZIP and install `app-release.apk`.

If the workflow fails, open the failed step and share the complete error section. Do not change random files before checking the error.
