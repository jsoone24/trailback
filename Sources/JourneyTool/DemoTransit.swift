import Foundation

enum DemoTransit {
    static func write(to root: URL) throws -> URL {
        let folder = root.appendingPathComponent("Synthetic-GTFS")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let files = [
            "agency.txt": "agency_id,agency_name,agency_url,agency_timezone\na,Synthetic Journey Transit,https://example.org,Asia/Seoul\n",
            "stops.txt": "stop_id,stop_name,stop_lat,stop_lon\nA,\"Synthetic station, East\",37,127\nB,Synthetic interchange,37,127.01\nC,Synthetic destination,37.01,127.01\n",
            "routes.txt": "route_id,agency_id,route_short_name,route_type\nr,a,Fixture Rail,2\nb,a,Fixture Bus,3\n",
            "trips.txt": "route_id,service_id,trip_id,shape_id\nr,s,rail,rs\nb,s,bus,bs\n",
            "stop_times.txt": "trip_id,arrival_time,departure_time,stop_id,stop_sequence,shape_dist_traveled\nrail,09:00:00,09:00:00,A,1,0\nrail,09:10:00,09:10:00,B,2,2\nbus,09:15:00,09:15:00,B,1,0\nbus,09:25:00,09:25:00,C,2,2\n",
            "shapes.txt": "shape_id,shape_pt_lat,shape_pt_lon,shape_pt_sequence,shape_dist_traveled\nrs,37,127,0,0\nrs,37.001,127.005,1,1\nrs,37,127.01,2,2\nbs,37,127.01,0,0\nbs,37.005,127.011,1,1\nbs,37.01,127.01,2,2\n",
            "calendar_dates.txt": "service_id,date,exception_type\ns,20260614,1\n",
            "transfers.txt": "from_stop_id,to_stop_id,transfer_type,min_transfer_time\nB,B,2,120\n",
            "ATTRIBUTION.txt": "Authored synthetic GTFS development fixture, not a real agency, timetable or user journey. example.org is documentation only; do not fetch it.\n"
        ]
        for (name, text) in files { try Data(text.utf8).write(to: folder.appendingPathComponent(name), options: .withoutOverwriting) }
        let alternativeFolder = root.appendingPathComponent("Synthetic-GTFS-Alternatives")
        try FileManager.default.createDirectory(at: alternativeFolder, withIntermediateDirectories: false)
        var alternatives = files
        alternatives["trips.txt", default: ""] += "r,s,rail-later,rs\n"
        alternatives["stop_times.txt", default: ""] += "rail-later,09:02:00,09:02:00,A,1,0\nrail-later,09:12:00,09:12:00,B,2,2\n"
        alternatives["ATTRIBUTION.txt", default: ""] += "Alternative fixture adds a second synthetic rail service at 09:02, arriving 09:12, connecting to the same 09:15 bus.\n"
        for (name, text) in alternatives { try Data(text.utf8).write(to: alternativeFolder.appendingPathComponent(name), options: .withoutOverwriting) }
        let gpx = "<gpx><trk><trkseg><trkpt lat='37' lon='127'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='37' lon='127.01'><time>2026-06-14T00:10:00Z</time></trkpt><trkpt lat='37' lon='127.01'><time>2026-06-14T00:15:00Z</time></trkpt><trkpt lat='37.01' lon='127.01'><time>2026-06-14T00:25:00Z</time></trkpt></trkseg></trk></gpx>"
        try Data(gpx.utf8).write(to: root.appendingPathComponent("Synthetic-transit-track.gpx"), options: .withoutOverwriting)
        try Data("Synthetic GTFS: service 20260614 only, Asia/Seoul. Rail A→B 09:00–09:10; Bus B→C 09:15–09:25; 120 s transfer minimum, 300 s available. Each shape has a curved interior vertex. Retain Synthetic-GTFS-Alternatives separately to compare a second rail service at 09:02–09:12. Published schedule matching is inferred; the synthetic GPS points do not prove a real trip.\n".utf8).write(to: root.appendingPathComponent("TRANSIT_GROUND_TRUTH.txt"), options: .withoutOverwriting)
        return folder
    }
}
