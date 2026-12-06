import SwiftUI

struct DevicesView: View {
    @EnvironmentObject var model: AppModel
    @State private var ip = ""

    var body: some View {
        NavigationView {
            List {
                Section {
                    if model.devices.isEmpty && !model.scanning {
                        Text("ملقتش تلفزيونات. اتأكد إن التلفزيون شغال وعلى نفس الواي فاي، ودوس تحديث.")
                            .font(.callout).foregroundColor(.gray)
                    }
                    ForEach(model.devices) { d in
                        Button { model.choose(d) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "tv").font(.title3).foregroundColor(.accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(d.name).foregroundColor(.white)
                                    Text(d.model.isEmpty ? d.host : "\(d.model) • \(d.host)")
                                        .font(.caption).foregroundColor(.gray)
                                }
                                Spacer()
                                if model.selected == d {
                                    Image(systemName: "checkmark.circle.fill").foregroundColor(.accentColor)
                                }
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("التلفزيونات اللي على الشبكة")
                        if model.scanning { ProgressView().padding(.leading, 6) }
                    }
                }

                Section {
                    TextField("مثلاً 192.168.1.20", text: $ip)
                        .keyboardType(.numbersAndPunctuation)
                        .disableAutocorrection(true)
                        .textInputAutocapitalization(.never)
                        .environment(\.layoutDirection, .leftToRight)
                    Button("اتصل بالعنوان ده") { Task { await model.connect(ip: ip) } }
                        .disabled(ip.trimmingCharacters(in: .whitespaces).isEmpty || model.scanning)
                } header: {
                    Text("أو اكتب عنوان التلفزيون (IP)")
                } footer: {
                    Text("تلاقيه في التلفزيون: Settings ← General ← Network ← Network Status ← IP Settings")
                }

                Section {
                    Text("• أول مرة الموبايل هيسألك عن \"Local Network\": دوس Allow. لو رفضت بالغلط: Settings ← Privacy & Security ← Local Network ← فعّل Shasha.")
                    Text("• أول مرة تبعت فيلم، التلفزيون ممكن يطلع رسالة بيسأل تسمح للجهاز: اختار Allow بالريموت.")
                } header: {
                    Text("لو التلفزيون مش ظاهر")
                }
                .font(.footnote)
                .foregroundColor(.gray)
            }
            .navigationTitle("اختار التلفزيون")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("قفل") { model.showDevices = false }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await model.scan() } } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(model.scanning)
                }
            }
            .task { await model.scan() }
        }
    }
}
