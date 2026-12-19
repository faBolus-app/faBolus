import PhoneApp
import SwiftUI

/// faBolus's own third-party components and their licences (`SoftwareLicences`), each opening its licence.
struct SoftwareLicencesView: View {
    var body: some View {
        Form {
            Section {
                ForEach(SoftwareLicences.components) { component in
                    NavigationLink {
                        SoftwareLicenceView(component: component)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(component.name)
                            Text(component.licence.name).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: {
                Text(SoftwareLicences.footer)
            }
        }
        .navigationTitle(SoftwareLicences.title)
    }
}

/// One component: what faBolus took from it, its copyright and its licence, in full where the app carries the text.
struct SoftwareLicenceView: View {
    let component: SoftwareComponent

    var body: some View {
        Form {
            Section {
                Text(component.use)
                LabeledContent("Source", value: component.source)
            }
            Section(SoftwareLicences.licenceHeader) {
                Text(component.licence.name).font(.headline)
                Text(component.copyright)
                if component.licence == .mit {
                    Text(SoftwareLicences.mitText).font(.footnote).foregroundStyle(.secondary)
                } else if let url = component.licence.textURL {
                    Link(SoftwareLicences.fullText, destination: url)
                }
            }
        }
        .navigationTitle(component.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
